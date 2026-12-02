# frozen_string_literal: true

require_relative 'cards'

module Kabooz
  # Memory-based AI bot that only acts on cards it has legally seen.
  # Never peeks at blind draw-pile cards!
  class BotBrain
    def initialize(bot_id)
      @bot_id = bot_id
      @known = {} # key: "#{player_id}:#{slot_index}" => card hash
      @last_round = 0
    end

    def sync_round(engine)
      return if @last_round == engine.round_number
      @last_round = engine.round_number
      @known = {}

      me = engine.find_player(@bot_id)
      return unless me
      [2, 3].each do |slot|
        card = engine.card_at(me, slot)
        remember(@bot_id, slot, card) if card
      end
    end

    def remember(player_id, slot_index, card)
      key = "#{player_id}:#{slot_index}"
      if card
        @known[key] = card
      else
        @known.delete(key)
      end
    end

    def forget(player_id, slot_index)
      @known.delete("#{player_id}:#{slot_index}")
    end

    def known_card(player_id, slot_index, engine)
      actual = engine.card_at(engine.find_player(player_id), slot_index)
      return nil if actual.nil?
      mem = @known["#{player_id}:#{slot_index}"]
      return nil if mem.nil?
      mem[:id] == actual[:id] ? mem : nil
    end

    def maybe_snap_claim(engine)
      return false unless engine.can_snap?(@bot_id)
      top = engine.discard_pile.last
      return false unless top

      target = find_known_match(engine, top[:rank])
      return false unless target

      return false if rand > 0.7
      engine.claim_snap(@bot_id)[:ok]
    end

    def act_snap(engine)
      snap = engine.snap_state
      return false unless snap && snap[:claimer_id] == @bot_id

      if snap[:step] == :give_card
        me = engine.find_player(@bot_id)
        slot = pick_highest_or_unknown_own_slot(engine, me)
        if slot
          forget(@bot_id, slot)
          engine.snap_give_card(@bot_id, slot)
        end
        return true
      end

      target = find_known_match(engine, snap[:target_rank])
      if target
        res = engine.snap_pick_card(@bot_id, target[:player_id], target[:slot_index])
        forget(target[:player_id], target[:slot_index]) if res[:matched]
        return true
      end

      engine.snap_finish(@bot_id)
      true
    end

    def act_turn(engine)
      sync_round(engine)
      return false unless engine.current_player && engine.current_player[:id] == @bot_id
      return false unless engine.phase == :playing || engine.phase == :final_round
      return false unless engine.snap_state.nil?

      me = engine.find_player(@bot_id)
      return false if me.nil?

      case engine.turn_subphase
      when :turn_start
        act_turn_start(engine, me)
      when :drawn_card
        act_drawn_card(engine, me)
      when :effect
        act_effect(engine, me)
      when :turn_end
        act_turn_end(engine, me)
      else
        false
      end
    end

    private

    def act_turn_end(engine, me)
      est_score, unknown_count = estimate_hand(engine, me)
      if engine.phase == :playing && engine.kaboo_caller_id.nil? && unknown_count == 0 && est_score <= 3
        engine.call_kaboo(@bot_id)
      else
        engine.end_turn_confirm(@bot_id)
      end
      true
    end

    def act_turn_start(engine, me)
      est_score, unknown_count = estimate_hand(engine, me)

      if engine.phase == :playing && engine.kaboo_caller_id.nil? && unknown_count == 0 && est_score <= 3
        engine.call_kaboo(@bot_id)
        return true
      end

      if engine.phase == :final_round && unknown_count == 0 && est_score <= 1
        engine.call_counter_kaboo(@bot_id)
        return true
      end

      # Take visible top discard if it's low (<= 3) and improves a worse/unknown slot
      top = engine.discard_pile.last
      if top && Cards.point_value(top) <= 3
        worst_slot, worst_val = worst_own_slot(engine, me)
        if worst_slot && (worst_val.nil? || worst_val > Cards.point_value(top) + 1)
          engine.draw_from_discard(@bot_id)
          return true
        end
      end

      engine.draw_from_deck(@bot_id)
      true
    end

    def act_drawn_card(engine, me)
      worst_slot, worst_val = worst_own_slot(engine, me)

      if engine.draw_source == :discard
        # Drawn card from discard pile is face-up and known
        taken = engine.drawn_card
        slot = worst_slot || first_occupied_slot(me)
        if slot
          engine.swap_drawn(@bot_id, slot)
          remember(@bot_id, slot, taken)
        end
        return true
      end

      # Drawn card from deck is BLIND (bot cannot see it!).
      # Strategy: if holding a known bad card (>= 7), blind-swap it out (and forget the new blind card!).
      # Otherwise flip it straight to discard (maybe triggering a 7-K power!).
      if worst_slot && worst_val && worst_val >= 7
        engine.swap_drawn(@bot_id, worst_slot)
        forget(@bot_id, worst_slot)
      else
        engine.discard_drawn(@bot_id)
      end
      true
    end

    def act_effect(engine, me)
      eff = engine.pending_effect
      return false unless eff && eff[:actor_id] == @bot_id

      if eff[:stage] == :reveal
        engine.effect_done(@bot_id)
        return true
      end

      if eff[:stage] == :decide && eff[:type] == :king_peek_swap
        t1, t2 = eff[:targets]
        c1 = eff[:revealed][0][:card]
        c2 = eff[:revealed][1][:card]
        remember(t1[:player_id], t1[:slot_index], c1)
        remember(t2[:player_id], t2[:slot_index], c2)

        do_swap = false
        if t1[:player_id] == @bot_id && t2[:player_id] != @bot_id
          do_swap = Cards.point_value(c2) < Cards.point_value(c1)
        elsif t2[:player_id] == @bot_id && t1[:player_id] != @bot_id
          do_swap = Cards.point_value(c1) < Cards.point_value(c2)
        end

        if do_swap
          remember(t1[:player_id], t1[:slot_index], c2)
          remember(t2[:player_id], t2[:slot_index], c1)
        end
        engine.effect_king_decide(@bot_id, do_swap: do_swap)
        return true
      end

      case eff[:type]
      when :peek_own
        slot = first_unknown_own_slot(engine, me) || first_occupied_slot(me)
        if slot
          res = engine.effect_peek(@bot_id, @bot_id, slot)
          remember(@bot_id, slot, res[:revealed]) if res[:ok]
        else
          engine.effect_skip(@bot_id)
        end
      when :peek_opponent
        opp_target = pick_opponent_slot(engine, prefer_unknown: true)
        if opp_target
          res = engine.effect_peek(@bot_id, opp_target[:player_id], opp_target[:slot_index])
          remember(opp_target[:player_id], opp_target[:slot_index], res[:revealed]) if res[:ok]
        else
          engine.effect_skip(@bot_id)
        end
      when :jack_swap
        my_slot, my_val = worst_own_slot(engine, me)
        opp_best = best_known_opponent_slot(engine)
        if my_slot && opp_best && (my_val.nil? || my_val > Cards.point_value(opp_best[:card]))
          old_my = known_card(@bot_id, my_slot, engine)
          old_opp = opp_best[:card]
          res = engine.effect_jack_swap(
            @bot_id,
            { player_id: @bot_id, slot_index: my_slot },
            { player_id: opp_best[:player_id], slot_index: opp_best[:slot_index] }
          )
          if res[:ok]
            remember(@bot_id, my_slot, old_opp)
            remember(opp_best[:player_id], opp_best[:slot_index], old_my)
          end
        else
          engine.effect_skip(@bot_id)
        end
      when :queen_swap
        my_slot, my_val = worst_own_slot(engine, me)
        opp_target = best_known_opponent_slot(engine) || pick_opponent_slot(engine, prefer_unknown: true)
        if my_slot && opp_target && (my_val.nil? || my_val >= 5)
          res = engine.effect_queen_swap(@bot_id, my_slot, opp_target[:player_id], opp_target[:slot_index])
          if res[:ok]
            remember(@bot_id, my_slot, res[:received])
            forget(opp_target[:player_id], opp_target[:slot_index])
          end
        else
          engine.effect_skip(@bot_id)
        end
      when :king_peek_swap
        my_slot, = worst_own_slot(engine, me)
        opp_target = pick_opponent_slot(engine, prefer_unknown: true)
        if my_slot && opp_target
          engine.effect_king_peek(
            @bot_id,
            { player_id: @bot_id, slot_index: my_slot },
            { player_id: opp_target[:player_id], slot_index: opp_target[:slot_index] }
          )
        else
          engine.effect_skip(@bot_id)
        end
      else
        engine.effect_skip(@bot_id)
      end

      true
    end

    def estimate_hand(engine, me)
      total = 0
      unknown = 0
      me[:cards].each_with_index do |c, idx|
        next if c.nil?
        mem = known_card(@bot_id, idx, engine)
        if mem
          total += Cards.point_value(mem)
        else
          unknown += 1
        end
      end
      [total, unknown]
    end

    def first_occupied_slot(player)
      player[:cards].index { |c| !c.nil? }
    end

    def first_unknown_own_slot(engine, me)
      me[:cards].each_with_index do |c, idx|
        next if c.nil?
        return idx if known_card(@bot_id, idx, engine).nil?
      end
      nil
    end

    def worst_own_slot(engine, me)
      best_slot = nil
      highest_val = -99
      unknown_slot = nil

      me[:cards].each_with_index do |c, idx|
        next if c.nil?
        mem = known_card(@bot_id, idx, engine)
        if mem
          v = Cards.point_value(mem)
          if v > highest_val
            highest_val = v
            best_slot = idx
          end
        else
          unknown_slot ||= idx
        end
      end

      if best_slot && highest_val >= 5
        [best_slot, highest_val]
      elsif unknown_slot
        [unknown_slot, nil]
      elsif best_slot
        [best_slot, highest_val]
      else
        [nil, nil]
      end
    end

    def pick_highest_or_unknown_own_slot(engine, me)
      slot, = worst_own_slot(engine, me)
      slot || first_occupied_slot(me)
    end

    def pick_opponent_slot(engine, prefer_unknown: true)
      opps = engine.players.select { |p| p[:id] != @bot_id && !p[:locked] && engine.active_card_count(p) > 0 }
      return nil if opps.empty?

      candidates = []
      opps.each do |opp|
        opp[:cards].each_with_index do |c, idx|
          next if c.nil?
          is_known = !known_card(opp[:id], idx, engine).nil?
          candidates << { player_id: opp[:id], slot_index: idx, known: is_known }
        end
      end
      return nil if candidates.empty?

      pool = prefer_unknown ? candidates.reject { |x| x[:known] } : candidates
      pool = candidates if pool.empty?
      pool.sample
    end

    def best_known_opponent_slot(engine)
      best = nil
      engine.players.each do |opp|
        next if opp[:id] == @bot_id || opp[:locked]
        opp[:cards].each_with_index do |c, idx|
          next if c.nil?
          mem = known_card(opp[:id], idx, engine)
          next unless mem
          if best.nil? || Cards.point_value(mem) < Cards.point_value(best[:card])
            best = { player_id: opp[:id], slot_index: idx, card: mem }
          end
        end
      end
      best
    end

    def find_known_match(engine, target_rank)
      me = engine.find_player(@bot_id)
      if me && !me[:locked]
        me[:cards].each_with_index do |c, idx|
          next if c.nil?
          mem = known_card(@bot_id, idx, engine)
          return { player_id: @bot_id, slot_index: idx } if mem && Cards.match_key(mem) == target_rank
        end
      end

      engine.players.each do |opp|
        next if opp[:id] == @bot_id || opp[:locked]
        opp[:cards].each_with_index do |c, idx|
          next if c.nil?
          mem = known_card(opp[:id], idx, engine)
          return { player_id: opp[:id], slot_index: idx } if mem && Cards.match_key(mem) == target_rank
        end
      end

      nil
    end
  end
end
