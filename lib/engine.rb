# frozen_string_literal: true

require 'securerandom'
require_relative 'cards'

module Kabooz
  class GameEngine
    attr_reader :room_code, :phase, :turn_subphase, :players, :config,
                :round_number, :draw_pile, :discard_pile, :current_player_index,
                :drawn_card, :draw_source, :pending_effect, :snap_state,
                :kaboo_caller_id, :counter_kaboo_ids, :final_turns_remaining,
                :last_round_summary, :match_winner_ids, :activity_log,
                :last_event, :host_id, :initial_peek_expires_at, :mismatch_flash

    MAX_PLAYERS = 8
    MIN_PLAYERS = 2

    def initialize(room_code:, host_name: nil, config: {})
      @room_code = room_code
      @config = {
        include_jokers: true,
        target_score: 100, # 0 = endless
        initial_peek_seconds: 15,
        snap_window_seconds: 8,
        turn_end_seconds: 3.2,
        bot_speed: 'normal' # 'chill' | 'normal' | 'fast'
      }.merge(config)

      @players = []
      @host_id = nil
      @phase = :lobby
      @turn_subphase = :turn_start
      @round_number = 0
      @starting_player_index = 0
      @current_player_index = 0

      @draw_pile = []
      @discard_pile = []
      @drawn_card = nil
      @draw_source = nil
      @pending_effect = nil
      @snap_state = nil
      @mismatch_flash = nil

      @kaboo_caller_id = nil
      @counter_kaboo_ids = []
      @final_turns_remaining = []
      @initial_peek_expires_at = nil
      @turn_end_expires_at = nil

      @last_round_summary = nil
      @match_winner_ids = []
      @activity_log = []
      @event_seq = 0
      @last_event = nil

      add_player(name: host_name, is_bot: false) if host_name
    end

    # =========================================================================
    # Lobby & Mid-Game Host Controls
    # =========================================================================

    def add_player(name:, is_bot: false, id: nil)
      return error('Game already in progress') unless @phase == :lobby
      return error("Room is full (max #{MAX_PLAYERS} players)") if @players.length >= MAX_PLAYERS

      clean_name = name.to_s.strip[0, 18]
      clean_name = is_bot ? "Bot #{@players.length + 1}" : "Player #{@players.length + 1}" if clean_name.empty?

      if @players.any? { |p| p[:name].downcase == clean_name.downcase }
        suffix = 2
        while @players.any? { |p| p[:name].downcase == "#{clean_name} #{suffix}".downcase }
          suffix += 1
        end
        clean_name = "#{clean_name} #{suffix}"
      end

      pid = id || (is_bot ? "bot_#{SecureRandom.hex(4)}" : "p_#{SecureRandom.hex(6)}")
      player = {
        id: pid,
        name: clean_name,
        is_bot: !!is_bot,
        connected: true,
        total_score: 0,
        cards: [],
        locked: false,
        initial_peek_ready: false
      }
      @players << player
      @host_id = pid if @host_id.nil? && !is_bot
      log_event("#{clean_name} joined the table.", type: :join, actor_id: pid, actor_name: clean_name)
      ok(player: player)
    end

    def remove_player(player_id)
      idx = @players.index { |p| p[:id] == player_id }
      return error('Player not found') if idx.nil?

      if @phase == :lobby
        removed = @players.delete_at(idx)
        reassign_host_if_needed(player_id)
        log_event("#{removed[:name]} left the lobby.", type: :leave, actor_name: removed[:name])
        return ok(removed: removed)
      end

      # Mid-game leave: if other humans exist, convert their seat to a bot so the table keeps flowing smoothly!
      p = @players[idx]
      other_humans = @players.any? { |pl| pl[:id] != player_id && !pl[:is_bot] && pl[:connected] }
      if other_humans
        p[:is_bot] = true
        p[:connected] = true
        p[:initial_peek_ready] = true
        old_name = p[:name]
        p[:name] = "#{old_name} (Bot)" unless p[:name].end_with?('(Bot)')
        reassign_host_if_needed(player_id)
        log_event("#{old_name} left — an AI bot took over their seat.", type: :leave, actor_id: player_id, actor_name: old_name)
        check_initial_peek_complete!
        ok(converted_to_bot: true, player_id: player_id)
      else
        # Solo player leaving their own bot table -> reset back to empty
        @players.delete_at(idx)
        reassign_host_if_needed(player_id)
        ok(removed: p)
      end
    end

    def set_connected(player_id, connected)
      p = find_player(player_id)
      return if p.nil?
      p[:connected] = connected
    end

    def update_config(actor_id, updates)
      return error('Only the host can change settings') unless actor_id == @host_id

      # Bot speed can be adjusted anytime (even mid-game!)
      if updates.key?(:bot_speed) || updates.key?('bot_speed')
        val = (updates.key?(:bot_speed) ? updates[:bot_speed] : updates['bot_speed']).to_s
        @config[:bot_speed] = %w[chill normal fast].include?(val) ? val : 'normal'
      end

      if @phase == :lobby
        if updates.key?(:include_jokers) || updates.key?('include_jokers')
          val = updates.key?(:include_jokers) ? updates[:include_jokers] : updates['include_jokers']
          @config[:include_jokers] = !!val
        end

        if updates.key?(:target_score) || updates.key?('target_score')
          val = (updates.key?(:target_score) ? updates[:target_score] : updates['target_score']).to_i
          @config[:target_score] = [0, 50, 100, 150, 200].include?(val) ? val : 100
        end
      end

      ok
    end

    def restart_round(actor_id, custom_deck: nil)
      return error('Only the host can restart the round') unless actor_id == @host_id
      return error("Need at least #{MIN_PLAYERS} players") if @players.length < MIN_PLAYERS

      @round_number = [@round_number - 1, 0].max
      log_event('Host restarted the round.', type: :restart)
      start_round(custom_deck: custom_deck)
    end

    def new_match(actor_id, custom_deck: nil)
      return error('Only the host can start a new game') unless actor_id == @host_id
      return error("Need at least #{MIN_PLAYERS} players") if @players.length < MIN_PLAYERS

      @players.each { |p| p[:total_score] = 0 }
      @round_number = 0
      @match_winner_ids = []
      log_event('Host started a fresh match!', type: :new_match)
      start_round(custom_deck: custom_deck)
    end

    def return_to_lobby(actor_id)
      return error('Only the host can return to the lobby') unless actor_id == @host_id

      @players.each do |p|
        p[:total_score] = 0
        p[:cards] = []
        p[:locked] = false
        p[:initial_peek_ready] = false
      end
      @phase = :lobby
      @turn_subphase = :turn_start
      @round_number = 0
      @draw_pile = []
      @discard_pile = []
      @drawn_card = nil
      @draw_source = nil
      @pending_effect = nil
      @snap_state = nil
      @mismatch_flash = nil
      @kaboo_caller_id = nil
      @counter_kaboo_ids = []
      @final_turns_remaining = []
      @last_round_summary = nil
      @match_winner_ids = []
      @initial_peek_expires_at = nil
      @turn_end_expires_at = nil

      log_event('Returned to the table lobby.', type: :return_lobby)
      ok
    end

    def find_player(player_id)
      @players.find { |p| p[:id] == player_id }
    end

    def current_player
      @players[@current_player_index]
    end

    # =========================================================================
    # Round Lifecycle
    # =========================================================================

    def start_game(actor_id, custom_deck: nil)
      return error('Only the host can start the game') unless actor_id == @host_id
      return error("Need at least #{MIN_PLAYERS} players to start") if @players.length < MIN_PLAYERS
      return error('Game already started') unless @phase == :lobby || @phase == :match_over

      if @phase == :match_over
        @players.each { |p| p[:total_score] = 0 }
        @round_number = 0
        @match_winner_ids = []
      end

      start_round(custom_deck: custom_deck)
    end

    def start_next_round(actor_id, custom_deck: nil)
      return error('Only the host can start the next round') unless actor_id == @host_id
      return error('Round is not over yet') unless @phase == :round_over
      start_round(custom_deck: custom_deck)
    end

    def start_round(custom_deck: nil)
      @round_number += 1
      deck = custom_deck ? custom_deck.map(&:dup) : Cards.build_deck(include_jokers: @config[:include_jokers]).shuffle

      @players.each do |p|
        p[:cards] = Array.new(4) { deck.shift }
        p[:locked] = false
        p[:initial_peek_ready] = p[:is_bot]
      end

      starter = deck.shift
      @discard_pile = starter ? [starter] : []
      @draw_pile = deck

      @drawn_card = nil
      @draw_source = nil
      @pending_effect = nil
      @snap_state = nil
      @mismatch_flash = nil
      @kaboo_caller_id = nil
      @counter_kaboo_ids = []
      @final_turns_remaining = []
      @last_round_summary = nil
      @turn_end_expires_at = nil

      @starting_player_index = (@round_number - 1) % @players.length
      @current_player_index = @starting_player_index
      @phase = :initial_peek
      @turn_subphase = :turn_start
      @initial_peek_expires_at = Time.now.to_f + @config[:initial_peek_seconds]

      log_event("Round #{@round_number} dealt! Peek at your bottom 2 cards.", type: :round_start)
      check_initial_peek_complete!
      ok
    end

    def mark_initial_peek_ready(player_id)
      return error('Not in initial peek phase') unless @phase == :initial_peek
      p = find_player(player_id)
      return error('Player not found') if p.nil?

      p[:initial_peek_ready] = true
      check_initial_peek_complete!
      ok
    end

    def check_initial_peek_complete!(force: false)
      return unless @phase == :initial_peek
      all_ready = force || @players.all? { |p| p[:initial_peek_ready] || p[:is_bot] }
      return unless all_ready

      @phase = :playing
      @turn_subphase = :turn_start
      @initial_peek_expires_at = nil
      log_event("Cards hidden! #{current_player[:name]}'s turn.", type: :phase_playing, actor_id: current_player[:id], actor_name: current_player[:name])
    end

    # =========================================================================
    # Core Turn Actions (BLIND draw from deck!)
    # =========================================================================

    def draw_from_deck(player_id)
      err = validate_turn_start(player_id)
      return err if err

      card = pop_draw_pile!
      if card.nil?
        finish_round!(reason: 'Deck exhausted!')
        return ok(round_ended: true)
      end

      @drawn_card = card
      @draw_source = :deck
      @turn_subphase = :drawn_card
      log_event(
        "#{current_player[:name]} drew a blind card from the deck.",
        type: :draw_deck,
        actor_id: player_id,
        actor_name: current_player[:name],
        source: :deck
      )
      ok(blind: true)
    end

    def draw_from_discard(player_id)
      err = validate_turn_start(player_id)
      return err if err
      return error('Discard pile is empty') if @discard_pile.empty?

      card = @discard_pile.pop
      @drawn_card = card
      @draw_source = :discard
      @turn_subphase = :drawn_card
      log_event(
        "#{current_player[:name]} picked up #{Cards.label(card)} from the discard pile.",
        type: :draw_discard,
        actor_id: player_id,
        actor_name: current_player[:name],
        source: :discard,
        taken_card: serialize_card(card, revealed: true)
      )
      ok(card: card)
    end

    def discard_drawn(player_id)
      return error('Wait for active snap to finish') unless @snap_state.nil?
      return error('Not your turn') unless current_player && current_player[:id] == player_id
      return error('No drawn card to discard') unless @turn_subphase == :drawn_card && @drawn_card
      return error('Cards taken from the discard pile must be swapped into your hand') unless @draw_source == :deck

      card = @drawn_card
      @drawn_card = nil
      @draw_source = nil
      @discard_pile << card

      eff = Cards.effect_for(card)
      has_eff = eff && effect_has_valid_targets?(player_id, eff)

      log_event(
        "#{current_player[:name]} flipped #{Cards.label(card)} straight from Draw → Discard.",
        type: :discard,
        actor_id: player_id,
        actor_name: current_player[:name],
        source: :deck,
        discarded_card: serialize_card(card, revealed: true),
        triggered_effect: has_eff ? eff : nil
      )
      handle_post_discard_power_or_advance(player_id, card, trigger_power: true)
    end

    def swap_drawn(player_id, slot_index)
      return error('Wait for active snap to finish') unless @snap_state.nil?
      return error('Not your turn') unless current_player && current_player[:id] == player_id
      return error('No drawn card to swap') unless @turn_subphase == :drawn_card && @drawn_card

      slot_index = slot_index.to_i
      p = current_player
      old_card = card_at(p, slot_index)
      return error('Invalid card slot') if old_card.nil?

      from_deck = (@draw_source == :deck)
      incoming = @drawn_card
      p[:cards][slot_index] = incoming
      @drawn_card = nil
      @draw_source = nil
      @discard_pile << old_card

      # Any 7-K discarded from hand (whether swapped with a draw-pile OR discard-pile card) triggers its power!
      eff = Cards.effect_for(old_card)
      has_eff = eff && effect_has_valid_targets?(player_id, eff)

      msg = if from_deck
              "#{p[:name]} blind-swapped Draw Pile → Slot ##{slot_index + 1}, discarding #{Cards.label(old_card)}."
            else
              "#{p[:name]} took #{Cards.label(incoming)} → Slot ##{slot_index + 1}, discarding #{Cards.label(old_card)}."
            end

      log_event(
        msg,
        type: :swap_drawn,
        actor_id: player_id,
        actor_name: p[:name],
        source: from_deck ? :deck : :discard,
        slot_index: slot_index,
        taken_card: from_deck ? nil : serialize_card(incoming, revealed: true),
        discarded_card: serialize_card(old_card, revealed: true),
        triggered_effect: has_eff ? eff : nil
      )

      handle_post_discard_power_or_advance(player_id, old_card, trigger_power: true)
    end

    def end_turn_confirm(player_id)
      return error('Game is not active') unless @phase == :playing || @phase == :final_round
      return error('Wait for active snap to finish') unless @snap_state.nil?
      return error('Not your turn') unless current_player && current_player[:id] == player_id
      return error('Finish your turn action first') unless @turn_subphase == :turn_end

      advance_to_next_player!
      ok
    end

    # =========================================================================
    # Kaboo & Counter-Kaboo
    # =========================================================================

    def call_kaboo(player_id)
      return error('Game is not active') unless @phase == :playing
      return error('Wait for active snap to finish') unless @snap_state.nil?
      return error('Not your turn') unless current_player && current_player[:id] == player_id
      return error('Call KABOO at the start or end of your turn') unless @turn_subphase == :turn_start || @turn_subphase == :turn_end
      return error('KABOO has already been called') unless @kaboo_caller_id.nil?

      p = current_player
      @kaboo_caller_id = player_id
      p[:locked] = true
      @phase = :final_round
      @turn_subphase = :turn_start
      @turn_end_expires_at = nil
      @final_turns_remaining = ordered_other_player_ids_after(@current_player_index, exclude_id: player_id)

      log_event("🔔 #{p[:name]} called KABOO! Their cards are locked — final round begins!", type: :kaboo, actor_id: player_id, actor_name: p[:name])

      if @final_turns_remaining.empty?
        finish_round!(reason: 'Final round complete!')
      else
        advance_to_player_id!(@final_turns_remaining.first)
      end
      ok
    end

    def call_counter_kaboo(player_id)
      err = validate_turn_start(player_id)
      return err if err
      return error('Counter-KABOO is only allowed during the final round') unless @phase == :final_round
      return error('You already called KABOO') if player_id == @kaboo_caller_id || @counter_kaboo_ids.include?(player_id)

      p = current_player
      @counter_kaboo_ids << player_id
      p[:locked] = true
      @final_turns_remaining.delete(player_id)

      log_event("⚡ #{p[:name]} called COUNTER-KABOO! Turn skipped & cards locked!", type: :counter_kaboo, actor_id: player_id, actor_name: p[:name])

      if @final_turns_remaining.empty?
        finish_round!(reason: 'Final round complete!')
      else
        advance_to_player_id!(@final_turns_remaining.first)
      end
      ok
    end

    # =========================================================================
    # Effect Card Resolution (7, 8, 9, 10, J, Q, K)
    # =========================================================================

    def effect_skip(player_id)
      err = validate_effect_actor(player_id)
      return err if err
      return error('Finish viewing revealed cards first') if @pending_effect[:stage] == :reveal

      actor = find_player(player_id)
      eff_type = @pending_effect[:type]
      @pending_effect = nil
      log_event("#{actor[:name]} skipped #{effect_title(eff_type)}.", type: :effect_skip, actor_id: player_id, actor_name: actor[:name])
      end_turn!
      ok
    end

    def effect_peek(player_id, target_player_id, slot_index)
      err = validate_effect_actor(player_id)
      return err if err
      return error('Not waiting for peek selection') unless @pending_effect[:stage] == :select

      eff = @pending_effect[:type]
      slot_index = slot_index.to_i
      target = find_player(target_player_id)
      return error('Target player not found') if target.nil?
      return error('Target player cards are locked') if target[:locked]

      if eff == :peek_own
        return error('You must pick one of your own cards') unless target_player_id == player_id
      elsif eff == :peek_opponent
        return error("You must pick an opponent's card") if target_player_id == player_id
      else
        return error('Current effect is not a peek effect')
      end

      card = card_at(target, slot_index)
      return error('Empty card slot') if card.nil?

      @pending_effect[:stage] = :reveal
      @pending_effect[:revealed] = [{ player_id: target_player_id, slot_index: slot_index, card: card }]
      @pending_effect[:expires_at] = Time.now.to_f + 6.0

      actor = find_player(player_id)
      desc = eff == :peek_own ? "#{actor[:name]} peeked at their own Slot ##{slot_index + 1}." : "#{actor[:name]} peeked at #{target[:name]}'s Slot ##{slot_index + 1}."
      log_event(
        desc,
        type: :effect_peek,
        actor_id: player_id,
        actor_name: actor[:name],
        target_player_id: target_player_id,
        target_player_name: target[:name],
        slot_index: slot_index
      )
      ok(revealed: card)
    end

    def effect_jack_swap(player_id, target1, target2)
      err = validate_effect_actor(player_id)
      return err if err
      return error('Current effect is not Jack swap') unless @pending_effect[:type] == :jack_swap && @pending_effect[:stage] == :select

      p1, s1, c1, err1 = resolve_target_slot(target1)
      return err1 if err1
      p2, s2, c2, err2 = resolve_target_slot(target2)
      return err2 if err2
      return error('Pick two different cards to swap') if p1[:id] == p2[:id] && s1 == s2

      p1[:cards][s1] = c2
      p2[:cards][s2] = c1
      @pending_effect = nil

      actor = find_player(player_id)
      log_event(
        "🃏 #{actor[:name]} (Jack) blind-swapped #{p1[:name]} ##{s1 + 1} ⇄ #{p2[:name]} ##{s2 + 1}.",
        type: :effect_swap,
        actor_id: player_id,
        actor_name: actor[:name],
        targets: [
          { player_id: p1[:id], player_name: p1[:name], slot_index: s1 },
          { player_id: p2[:id], player_name: p2[:name], slot_index: s2 }
        ]
      )
      end_turn!
      ok
    end

    def effect_queen_swap(player_id, own_slot, opp_player_id, opp_slot)
      err = validate_effect_actor(player_id)
      return err if err
      return error('Current effect is not Queen swap') unless @pending_effect[:type] == :queen_swap && @pending_effect[:stage] == :select
      return error('Must pick an opponent card to swap with') if opp_player_id == player_id

      actor, s1, c1, err1 = resolve_target_slot({ player_id: player_id, slot_index: own_slot })
      return err1 if err1
      opp, s2, c2, err2 = resolve_target_slot({ player_id: opp_player_id, slot_index: opp_slot })
      return err2 if err2

      actor[:cards][s1] = c2
      opp[:cards][s2] = c1

      @pending_effect[:stage] = :reveal
      @pending_effect[:revealed] = [{ player_id: player_id, slot_index: s1, card: c2 }]
      @pending_effect[:expires_at] = Time.now.to_f + 6.0

      log_event(
        "👑 #{actor[:name]} (Queen) swapped #{actor[:name]} ##{s1 + 1} ⇄ #{opp[:name]} ##{s2 + 1} and peeked!",
        type: :effect_queen_swap,
        actor_id: player_id,
        actor_name: actor[:name],
        targets: [
          { player_id: actor[:id], player_name: actor[:name], slot_index: s1 },
          { player_id: opp[:id], player_name: opp[:name], slot_index: s2 }
        ]
      )
      ok(received: c2)
    end

    def effect_king_peek(player_id, target1, target2)
      err = validate_effect_actor(player_id)
      return err if err
      return error('Current effect is not King peek') unless @pending_effect[:type] == :king_peek_swap && @pending_effect[:stage] == :select

      p1, s1, c1, err1 = resolve_target_slot(target1)
      return err1 if err1
      p2, s2, c2, err2 = resolve_target_slot(target2)
      return err2 if err2
      return error('Pick two different cards to inspect') if p1[:id] == p2[:id] && s1 == s2

      @pending_effect[:stage] = :decide
      @pending_effect[:targets] = [
        { player_id: p1[:id], player_name: p1[:name], slot_index: s1 },
        { player_id: p2[:id], player_name: p2[:name], slot_index: s2 }
      ]
      @pending_effect[:revealed] = [
        { player_id: p1[:id], slot_index: s1, card: c1 },
        { player_id: p2[:id], slot_index: s2, card: c2 }
      ]
      @pending_effect[:expires_at] = Time.now.to_f + 12.0

      actor = find_player(player_id)
      log_event(
        "♚ #{actor[:name]} (King) is inspecting #{p1[:name]} ##{s1 + 1} & #{p2[:name]} ##{s2 + 1}…",
        type: :effect_king_peek,
        actor_id: player_id,
        actor_name: actor[:name],
        targets: @pending_effect[:targets]
      )
      ok(cards: [c1, c2])
    end

    def effect_king_decide(player_id, do_swap:)
      err = validate_effect_actor(player_id)
      return err if err
      return error('Not waiting for King swap decision') unless @pending_effect[:type] == :king_peek_swap && @pending_effect[:stage] == :decide

      t1, t2 = @pending_effect[:targets]
      p1 = find_player(t1[:player_id])
      p2 = find_player(t2[:player_id])
      s1 = t1[:slot_index]
      s2 = t2[:slot_index]

      actor = find_player(player_id)
      if do_swap && p1 && p2 && card_at(p1, s1) && card_at(p2, s2)
        tmp = p1[:cards][s1]
        p1[:cards][s1] = p2[:cards][s2]
        p2[:cards][s2] = tmp
        log_event(
          "♚ #{actor[:name]} (King) SWAPPED #{p1[:name]} ##{s1 + 1} ⇄ #{p2[:name]} ##{s2 + 1}!",
          type: :effect_king_swap,
          actor_id: player_id,
          actor_name: actor[:name],
          swapped: true,
          targets: [t1, t2]
        )
      else
        log_event(
          "♚ #{actor[:name]} (King) KEPT #{p1[:name]} ##{s1 + 1} & #{p2[:name]} ##{s2 + 1} as is.",
          type: :effect_king_keep,
          actor_id: player_id,
          actor_name: actor[:name],
          swapped: false,
          targets: [t1, t2]
        )
      end

      @pending_effect = nil
      end_turn!
      ok
    end

    def effect_done(player_id)
      err = validate_effect_actor(player_id)
      return err if err
      return error('Nothing to confirm') unless @pending_effect[:stage] == :reveal

      @pending_effect = nil
      end_turn!
      ok
    end

    # =========================================================================
    # Snap / Tap Discard Pile ("Getting rid of cards")
    # =========================================================================

    def can_snap?(player_id)
      return false unless @phase == :playing || @phase == :final_round
      return false unless @snap_state.nil?
      return false if @discard_pile.empty?
      return false if @turn_subphase == :drawn_card
      if @turn_subphase == :effect && @pending_effect && @pending_effect[:stage] != :select
        return false
      end

      p = find_player(player_id)
      return false if p.nil? || p[:locked]
      true
    end

    def claim_snap(player_id)
      return error('Cannot tap discard pile right now') unless can_snap?(player_id)

      p = find_player(player_id)
      top = @discard_pile.last
      @snap_state = {
        claimer_id: player_id,
        target_rank: top[:rank],
        step: :pick_card,
        give_to_player_id: nil,
        give_to_slot: nil,
        matched_count: 0,
        started_at: Time.now.to_f,
        expires_at: Time.now.to_f + @config[:snap_window_seconds]
      }
      log_event("⚡ #{p[:name]} tapped to match #{top[:rank]}!", type: :snap_claim, actor_id: player_id, actor_name: p[:name], rank: top[:rank])
      ok
    end

    def snap_pick_card(player_id, target_player_id, slot_index)
      return error('No active snap') if @snap_state.nil?
      return error('Another player claimed the tap') unless @snap_state[:claimer_id] == player_id
      return error('First give one of your cards to the opponent slot') unless @snap_state[:step] == :pick_card

      target = find_player(target_player_id)
      slot_index = slot_index.to_i
      return error('Target player not found') if target.nil?
      return error('Target player cards are locked') if target[:locked]

      card = card_at(target, slot_index)
      return error('Empty card slot') if card.nil?

      claimer = find_player(player_id)
      if Cards.match_key(card) == @snap_state[:target_rank]
        target[:cards][slot_index] = nil
        compact_extra_slots!(target)
        @discard_pile << card
        @snap_state[:matched_count] += 1
        @snap_state[:expires_at] = Time.now.to_f + @config[:snap_window_seconds]

        if target_player_id == player_id
          log_event(
            "🎯 #{claimer[:name]} matched & shed #{Cards.label(card)} from Slot ##{slot_index + 1}!",
            type: :snap_match,
            actor_id: player_id,
            actor_name: claimer[:name],
            target_player_id: player_id,
            slot_index: slot_index,
            discarded_card: serialize_card(card, revealed: true)
          )
          if check_zero_cards_auto_kaboo!(claimer)
            @snap_state = nil
            return ok(matched: true, auto_kaboo: true)
          end
          ok(matched: true)
        else
          log_event(
            "🎯 #{claimer[:name]} matched #{target[:name]}'s #{Cards.label(card)} (Slot ##{slot_index + 1})! Giving them a card…",
            type: :snap_match_opponent,
            actor_id: player_id,
            actor_name: claimer[:name],
            target_player_id: target_player_id,
            target_player_name: target[:name],
            slot_index: slot_index,
            discarded_card: serialize_card(card, revealed: true)
          )
          if active_card_count(claimer) > 0
            @snap_state[:step] = :give_card
            @snap_state[:give_to_player_id] = target_player_id
            @snap_state[:give_to_slot] = slot_index
          else
            check_zero_cards_auto_kaboo!(target)
            @snap_state = nil
          end
          ok(matched: true, must_give_card: @snap_state && @snap_state[:step] == :give_card)
        end
      else
        @mismatch_flash = {
          player_id: target_player_id,
          slot_index: slot_index,
          card: card,
          claimer_id: player_id,
          expires_at: Time.now.to_f + 2.2
        }
        penalty = add_penalty_card!(claimer)
        @snap_state = nil
        @turn_end_expires_at = Time.now.to_f + @config[:turn_end_seconds] if @turn_subphase == :turn_end
        log_event(
          "❌ #{claimer[:name]} missed! Slot ##{slot_index + 1} was #{Cards.label(card)} — +1 penalty card!",
          type: :snap_miss,
          actor_id: player_id,
          actor_name: claimer[:name],
          target_player_id: target_player_id,
          slot_index: slot_index,
          card: serialize_card(card, revealed: true)
        )
        if penalty.nil? && @draw_pile.empty? && @discard_pile.length <= 1
          finish_round!(reason: 'Deck exhausted!')
        end
        ok(matched: false, penalty: true)
      end
    end

    def snap_give_card(player_id, own_slot_index)
      return error('No active snap') if @snap_state.nil?
      return error('Another player claimed the tap') unless @snap_state[:claimer_id] == player_id
      return error('Not waiting to give a card') unless @snap_state[:step] == :give_card

      claimer = find_player(player_id)
      own_slot_index = own_slot_index.to_i
      card = card_at(claimer, own_slot_index)
      return error('Select one of your own cards to give') if card.nil?

      opp = find_player(@snap_state[:give_to_player_id])
      opp_slot = @snap_state[:give_to_slot]

      claimer[:cards][own_slot_index] = nil
      compact_extra_slots!(claimer)

      while opp[:cards].length <= opp_slot
        opp[:cards] << nil
      end
      opp[:cards][opp_slot] = card

      @snap_state[:step] = :pick_card
      @snap_state[:give_to_player_id] = nil
      @snap_state[:give_to_slot] = nil
      @snap_state[:expires_at] = Time.now.to_f + @config[:snap_window_seconds]

      log_event(
        "🎁 #{claimer[:name]} slid their ##{own_slot_index + 1} → #{opp[:name]}'s ##{opp_slot + 1}.",
        type: :snap_give,
        actor_id: player_id,
        actor_name: claimer[:name],
        source_slot: own_slot_index,
        target_player_id: opp[:id],
        target_player_name: opp[:name],
        slot_index: opp_slot
      )

      if check_zero_cards_auto_kaboo!(claimer)
        @snap_state = nil
        return ok(auto_kaboo: true)
      end

      ok
    end

    def snap_finish(player_id)
      return error('No active snap') if @snap_state.nil?
      return error('Another player claimed the tap') unless @snap_state[:claimer_id] == player_id
      return error('You must give a card to the opponent first') if @snap_state[:step] == :give_card

      claimer = find_player(player_id)
      if @snap_state[:matched_count] == 0
        add_penalty_card!(claimer)
        log_event("⏱️ #{claimer[:name]} tapped without matching — +1 penalty card!", type: :snap_penalty, actor_id: player_id, actor_name: claimer[:name])
      else
        log_event("#{claimer[:name]} finished matching (#{@snap_state[:matched_count]} card#{@snap_state[:matched_count] == 1 ? '' : 's'}).", type: :snap_done, actor_id: player_id, actor_name: claimer[:name])
      end

      @snap_state = nil
      @turn_end_expires_at = Time.now.to_f + @config[:turn_end_seconds] if @turn_subphase == :turn_end
      validate_pending_effect_after_snap!
      ok
    end

    # =========================================================================
    # Timeouts / Ticker
    # =========================================================================

    def tick!(now = Time.now.to_f)
      changed = false

      if @mismatch_flash && now >= @mismatch_flash[:expires_at]
        @mismatch_flash = nil
        changed = true
      end

      if @phase == :initial_peek && @initial_peek_expires_at && now >= @initial_peek_expires_at
        check_initial_peek_complete!(force: true)
        changed = true
      end

      if @snap_state && now >= @snap_state[:expires_at]
        claimer = find_player(@snap_state[:claimer_id])
        if @snap_state[:step] == :give_card && claimer
          first_slot = claimer[:cards].index { |c| !c.nil? }
          snap_give_card(claimer[:id], first_slot) if first_slot
        end

        if @snap_state
          if @snap_state[:matched_count] == 0 && claimer
            add_penalty_card!(claimer)
            log_event("⏱️ #{claimer[:name]}'s tap timed out — +1 penalty card!", type: :snap_timeout, actor_id: claimer[:id], actor_name: claimer[:name])
          else
            log_event('Snap window closed.', type: :snap_done)
          end
          @snap_state = nil
          @turn_end_expires_at = now + @config[:turn_end_seconds] if @turn_subphase == :turn_end
          validate_pending_effect_after_snap!
        end
        changed = true
      end

      if @snap_state.nil? && @turn_subphase == :turn_end && @turn_end_expires_at && now >= @turn_end_expires_at
        advance_to_next_player!
        changed = true
      end

      if @snap_state.nil? && @turn_subphase == :effect && @pending_effect && @pending_effect[:expires_at] && now >= @pending_effect[:expires_at]
        if @pending_effect[:stage] == :reveal
          @pending_effect = nil
          end_turn!
          changed = true
        elsif @pending_effect[:stage] == :decide && @pending_effect[:type] == :king_peek_swap
          effect_king_decide(@pending_effect[:actor_id], do_swap: false)
          changed = true
        end
      end

      changed
    end

    # =========================================================================
    # Sanitized State Projection (Anti-Cheat + Blind Deck Draw!)
    # =========================================================================

    def state_for(viewer_id)
      now = Time.now.to_f
      reveal_all = (@phase == :round_over || @phase == :match_over)

      viewer_players = @players.map.with_index do |p, idx|
        cards_view = p[:cards].map.with_index do |card, slot_idx|
          if card.nil?
            nil
          elsif reveal_all
            serialize_card(card, revealed: true)
          elsif card_visible_to?(viewer_id, p[:id], slot_idx)
            serialize_card(card, revealed: true)
          else
            { id: card[:id], hidden: true }
          end
        end

        {
          id: p[:id],
          name: p[:name],
          is_bot: p[:is_bot],
          connected: p[:connected],
          total_score: p[:total_score],
          locked: p[:locked],
          initial_peek_ready: p[:initial_peek_ready],
          is_host: p[:id] == @host_id,
          is_current_turn: (@phase == :playing || @phase == :final_round) && idx == @current_player_index,
          is_kaboo_caller: p[:id] == @kaboo_caller_id,
          is_counter_kaboo: @counter_kaboo_ids.include?(p[:id]),
          card_count: active_card_count(p),
          cards: cards_view
        }
      end

      # Per User Rule #2: Cards drawn from the Draw Pile stay BLIND (hidden even to the player who drew it!)
      # Only cards taken from the face-up Discard Pile are visible.
      drawn_view = nil
      if @drawn_card
        if @draw_source == :discard
          drawn_view = serialize_card(@drawn_card, revealed: true)
        else
          drawn_view = { id: @drawn_card[:id], hidden: true }
        end
      end

      effect_view = nil
      if @pending_effect
        is_actor = (@pending_effect[:actor_id] == viewer_id)
        effect_view = {
          type: @pending_effect[:type],
          actor_id: @pending_effect[:actor_id],
          stage: @pending_effect[:stage],
          targets: @pending_effect[:targets],
          revealed: is_actor ? (@pending_effect[:revealed] || []).map { |r| { player_id: r[:player_id], slot_index: r[:slot_index], card: serialize_card(r[:card], revealed: true) } } : [],
          remaining_ms: @pending_effect[:expires_at] ? [((@pending_effect[:expires_at] - now) * 1000).to_i, 0].max : nil
        }
      end

      snap_view = nil
      if @snap_state
        snap_view = {
          claimer_id: @snap_state[:claimer_id],
          target_rank: @snap_state[:target_rank],
          step: @snap_state[:step],
          give_to_player_id: @snap_state[:give_to_player_id],
          give_to_slot: @snap_state[:give_to_slot],
          matched_count: @snap_state[:matched_count],
          remaining_ms: [((@snap_state[:expires_at] - now) * 1000).to_i, 0].max
        }
      end

      {
        room_code: @room_code,
        phase: @phase,
        turn_subphase: @turn_subphase,
        round_number: @round_number,
        config: @config,
        host_id: @host_id,
        you_id: viewer_id,
        players: viewer_players,
        current_player_id: current_player ? current_player[:id] : nil,
        draw_pile_count: @draw_pile.length,
        discard_count: @discard_pile.length,
        top_discard: @discard_pile.last ? serialize_card(@discard_pile.last, revealed: true) : nil,
        drawn_card: drawn_view,
        draw_source: @draw_source,
        pending_effect: effect_view,
        snap_state: snap_view,
        can_snap: can_snap?(viewer_id),
        kaboo_caller_id: @kaboo_caller_id,
        counter_kaboo_ids: @counter_kaboo_ids,
        initial_peek_remaining_ms: @initial_peek_expires_at ? [((@initial_peek_expires_at - now) * 1000).to_i, 0].max : nil,
        turn_end_remaining_ms: (@turn_subphase == :turn_end && @snap_state.nil? && @turn_end_expires_at) ? [((@turn_end_expires_at - now) * 1000).to_i, 0].max : nil,
        last_round_summary: @last_round_summary,
        match_winner_ids: @match_winner_ids,
        activity_log: @activity_log.last(18),
        last_event: @last_event
      }
    end

    # =========================================================================
    # Helpers
    # =========================================================================

    def active_card_count(player)
      player[:cards].count { |c| !c.nil? }
    end

    def hand_points(player)
      player[:cards].compact.sum { |c| Cards.point_value(c) }
    end

    def card_at(player, slot_index)
      return nil if player.nil? || slot_index.nil? || slot_index < 0 || slot_index >= player[:cards].length
      player[:cards][slot_index]
    end

    private

    def reassign_host_if_needed(departing_id)
      return unless @host_id == departing_id
      next_human = @players.find { |p| !p[:is_bot] }
      @host_id = next_human ? next_human[:id] : nil
    end

    def ok(extra = {})
      { ok: true }.merge(extra)
    end

    def error(msg)
      { ok: false, error: msg }
    end

    def validate_turn_start(player_id)
      return error('Game is not active') unless @phase == :playing || @phase == :final_round
      return error('Wait for active snap to finish') unless @snap_state.nil?
      return error('Not your turn') unless current_player && current_player[:id] == player_id
      return error('Complete current action first') unless @turn_subphase == :turn_start
      nil
    end

    def validate_effect_actor(player_id)
      return error('Wait for active snap to finish') unless @snap_state.nil?
      return error('No active effect') unless @turn_subphase == :effect && @pending_effect
      return error('Not your effect') unless @pending_effect[:actor_id] == player_id
      nil
    end

    def resolve_target_slot(target)
      pid = target[:player_id] || target['player_id']
      slot = (target[:slot_index] || target['slot_index']).to_i
      p = find_player(pid)
      return [nil, nil, nil, error('Target player not found')] if p.nil?
      return [nil, nil, nil, error("#{p[:name]}'s cards are locked")] if p[:locked]
      c = card_at(p, slot)
      return [nil, nil, nil, error('Empty card slot')] if c.nil?
      [p, slot, c, nil]
    end

    def handle_post_discard_power_or_advance(player_id, discarded_card, trigger_power:)
      effect = trigger_power ? Cards.effect_for(discarded_card) : nil

      if effect && effect_has_valid_targets?(player_id, effect)
        @turn_subphase = :effect
        @pending_effect = {
          type: effect,
          actor_id: player_id,
          stage: :select,
          revealed: [],
          targets: []
        }
        ok(effect: effect)
      else
        end_turn!
        ok(effect: nil)
      end
    end

    def effect_has_valid_targets?(actor_id, effect)
      actor = find_player(actor_id)
      unlocked_others = @players.select { |p| p[:id] != actor_id && !p[:locked] && active_card_count(p) > 0 }
      total_unlocked_cards = @players.reject { |p| p[:locked] }.sum { |p| active_card_count(p) }

      case effect
      when :peek_own
        !actor[:locked] && active_card_count(actor) > 0
      when :peek_opponent
        unlocked_others.any?
      when :queen_swap
        !actor[:locked] && active_card_count(actor) > 0 && unlocked_others.any?
      when :jack_swap, :king_peek_swap
        total_unlocked_cards >= 2
      else
        false
      end
    end

    def validate_pending_effect_after_snap!
      return unless @turn_subphase == :effect && @pending_effect
      unless effect_has_valid_targets?(@pending_effect[:actor_id], @pending_effect[:type])
        @pending_effect = nil
        end_turn!
      end
    end

    def end_turn!
      @drawn_card = nil
      @draw_source = nil
      @pending_effect = nil

      # During normal play (before KABOO is called), wait in :turn_end so the active player
      # can decide whether to Call KABOO or pass the turn to the next player!
      if @phase == :playing && @kaboo_caller_id.nil?
        @turn_subphase = :turn_end
        @turn_end_expires_at = Time.now.to_f + @config[:turn_end_seconds]
        return
      end

      advance_to_next_player!
    end

    def advance_to_next_player!
      @drawn_card = nil
      @draw_source = nil
      @pending_effect = nil
      @turn_subphase = :turn_start
      @turn_end_expires_at = nil

      if @phase == :final_round
        finished_id = current_player[:id]
        @final_turns_remaining.delete(finished_id)
        if @final_turns_remaining.empty?
          finish_round!(reason: 'Final round complete!')
        else
          advance_to_player_id!(@final_turns_remaining.first)
        end
      elsif @phase == :playing
        @current_player_index = (@current_player_index + 1) % @players.length
      end
    end

    def advance_to_player_id!(pid)
      idx = @players.index { |p| p[:id] == pid }
      @current_player_index = idx if idx
      @turn_subphase = :turn_start
    end

    def ordered_other_player_ids_after(start_idx, exclude_id:)
      result = []
      (1...@players.length).each do |offset|
        p = @players[(start_idx + offset) % @players.length]
        result << p[:id] unless p[:id] == exclude_id || p[:locked]
      end
      result
    end

    def check_zero_cards_auto_kaboo!(player)
      return false unless active_card_count(player) == 0

      if @phase == :playing && @kaboo_caller_id.nil?
        @kaboo_caller_id = player[:id]
        player[:locked] = true
        @phase = :final_round

        if @pending_effect && @pending_effect[:actor_id] == player[:id]
          @pending_effect = nil
          @turn_subphase = :turn_start
        end

        if current_player[:id] == player[:id]
          @final_turns_remaining = ordered_other_player_ids_after(@current_player_index, exclude_id: player[:id])
          log_event("🏆 #{player[:name]} cleared all cards — AUTO-KABOO! Final round begins!", type: :auto_kaboo, actor_id: player[:id], actor_name: player[:name])
          if @final_turns_remaining.empty?
            finish_round!(reason: 'Auto-KABOO complete!')
          else
            advance_to_player_id!(@final_turns_remaining.first)
          end
        else
          curr_id = current_player[:id]
          rest = ordered_other_player_ids_after(@current_player_index, exclude_id: player[:id])
          if @turn_subphase == :turn_end
            # Current player already completed their turn; everyone else gets 1 final turn
            @final_turns_remaining = rest.reject { |id| id == player[:id] || find_player(id)[:locked] }
            log_event("🏆 #{player[:name]} cleared all cards — AUTO-KABOO! Final round begins!", type: :auto_kaboo, actor_id: player[:id], actor_name: player[:name])
            if @final_turns_remaining.empty?
              finish_round!(reason: 'Auto-KABOO complete!')
            else
              advance_to_player_id!(@final_turns_remaining.first)
            end
          else
            @final_turns_remaining = ([curr_id] + rest).uniq.reject { |id| id == player[:id] || find_player(id)[:locked] }
            log_event("🏆 #{player[:name]} cleared all cards — AUTO-KABOO! Final round begins!", type: :auto_kaboo, actor_id: player[:id], actor_name: player[:name])
            finish_round!(reason: 'Auto-KABOO complete!') if @final_turns_remaining.empty?
          end
        end
        true
      elsif @phase == :final_round
        player[:locked] = true
        @final_turns_remaining.delete(player[:id])
        log_event("🏆 #{player[:name]} cleared all their cards (0 points)!", type: :auto_kaboo, actor_id: player[:id], actor_name: player[:name])
        if @final_turns_remaining.empty?
          finish_round!(reason: 'Final round complete!')
        elsif current_player[:id] == player[:id]
          advance_to_player_id!(@final_turns_remaining.first)
        end
        true
      else
        false
      end
    end

    def finish_round!(reason: 'Round complete!')
      @snap_state = nil
      @pending_effect = nil
      @drawn_card = nil
      @draw_source = nil
      @turn_subphase = :turn_start

      scores = {}
      @players.each { |p| scores[p[:id]] = hand_points(p) }

      caller_id = @kaboo_caller_id
      caller_succeeded = false
      if caller_id
        caller_score = scores[caller_id]
        tied_or_lower_others = @players.count { |p| p[:id] != caller_id && scores[p[:id]] <= caller_score }
        caller_succeeded = (caller_score <= 3 && tied_or_lower_others == 0)
      end

      winner_ids = []
      if caller_id && caller_succeeded
        winner_ids = [caller_id]
      else
        eligible = caller_id ? @players.reject { |p| p[:id] == caller_id } : @players
        best_other = eligible.map { |p| scores[p[:id]] }.min
        winner_ids = eligible.select { |p| scores[p[:id]] == best_other }.map { |p| p[:id] }
      end

      results = @players.map do |p|
        pid = p[:id]
        hp = scores[pid]
        won = winner_ids.include?(pid)
        penalty = 0
        status = :lost

        if won
          # Winner gets 0 points unless their hand total is negative (e.g. Red Kings), in which case keep the negative score!
          round_pts = hp < 0 ? hp : 0
          status = :won
        elsif pid == caller_id
          penalty = 20
          round_pts = hp + penalty
          status = :kaboo_failed
        elsif @counter_kaboo_ids.include?(pid)
          penalty = 20
          round_pts = hp + penalty
          status = :counter_kaboo_failed
        else
          round_pts = hp
        end

        p[:total_score] += round_pts
        {
          player_id: pid,
          name: p[:name],
          hand_points: hp,
          penalty: penalty,
          round_points: round_pts,
          total_score: p[:total_score],
          status: status,
          was_kaboo_caller: pid == caller_id,
          was_counter_kaboo: @counter_kaboo_ids.include?(pid)
        }
      end

      @last_round_summary = {
        round_number: @round_number,
        reason: reason,
        kaboo_caller_id: caller_id,
        kaboo_caller_succeeded: caller_succeeded,
        winner_ids: winner_ids,
        results: results
      }

      target = @config[:target_score].to_i
      if target > 0 && @players.any? { |p| p[:total_score] >= target }
        @phase = :match_over
        best_total = @players.map { |p| p[:total_score] }.min
        @match_winner_ids = @players.select { |p| p[:total_score] == best_total }.map { |p| p[:id] }
        winners_str = @players.select { |p| @match_winner_ids.include?(p[:id]) }.map { |p| p[:name] }.join(' & ')
        log_event("🏁 Match over! #{winners_str} won with #{best_total} points!", type: :match_over)
      else
        @phase = :round_over
        winners_str = @players.select { |p| winner_ids.include?(p[:id]) }.map { |p| p[:name] }.join(' & ')
        log_event("🎉 Round #{@round_number} won by #{winners_str}!", type: :round_over)
      end
    end

    def pop_draw_pile!
      if @draw_pile.empty? && @discard_pile.length > 1
        top = @discard_pile.pop
        @draw_pile = @discard_pile.shuffle
        @discard_pile = [top]
        log_event('♻️ Discard pile reshuffled into the draw pile.', type: :reshuffle)
      end
      @draw_pile.shift
    end

    def add_penalty_card!(player)
      card = pop_draw_pile!
      return nil if card.nil?

      empty_idx = player[:cards].index(&:nil?)
      if empty_idx
        player[:cards][empty_idx] = card
      else
        player[:cards] << card
      end
      card
    end

    def compact_extra_slots!(player)
      while player[:cards].length > 4 && player[:cards].last.nil?
        player[:cards].pop
      end
    end

    def card_visible_to?(viewer_id, owner_id, slot_idx)
      if @phase == :initial_peek && viewer_id == owner_id && (slot_idx == 2 || slot_idx == 3)
        p = find_player(owner_id)
        return true if p && !p[:initial_peek_ready]
      end

      if @pending_effect && @pending_effect[:actor_id] == viewer_id && @pending_effect[:revealed]
        return true if @pending_effect[:revealed].any? { |r| r[:player_id] == owner_id && r[:slot_index] == slot_idx }
      end

      if @mismatch_flash && @mismatch_flash[:player_id] == owner_id && @mismatch_flash[:slot_index] == slot_idx
        return true
      end

      false
    end

    def serialize_card(card, revealed: false)
      {
        id: card[:id],
        rank: card[:rank],
        suit: card[:suit],
        points: Cards.point_value(card),
        red: Cards.red?(card),
        effect: Cards.effect_for(card),
        revealed: revealed
      }
    end

    def effect_title(effect)
      {
        peek_own: 'Peek Own (7/8)',
        peek_opponent: 'Peek Opponent (9/10)',
        jack_swap: 'Jack Blind Swap',
        queen_swap: 'Queen Peek & Swap',
        king_peek_swap: 'King Look & Swap'
      }[effect] || effect.to_s
    end

    def log_event(message, extra = {})
      @event_seq += 1
      ev = { seq: @event_seq, message: message, ts: Time.now.to_f }.merge(extra)
      @last_event = ev
      @activity_log << ev
      @activity_log.shift while @activity_log.length > 40
    end
  end
end
