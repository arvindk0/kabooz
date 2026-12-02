# frozen_string_literal: true

require 'json'
require 'securerandom'
require_relative 'engine'
require_relative 'bot'

module Kabooz
  class Room
    BOT_NAMES = %w[Nova Pixel Kai Luna Atlas Echo Maya Zephyr].freeze
    BOT_STEP_DELAYS = {
      'chill'  => 2.1,
      'normal' => 1.45,
      'fast'   => 0.85
    }.freeze

    attr_reader :code, :engine, :mutex, :last_activity_at

    def initialize(code:, host_name:)
      @code = code
      @engine = GameEngine.new(room_code: code, host_name: host_name)
      @mutex = Mutex.new
      @conns_by_player = {}
      @tokens_by_player = {}
      @players_by_token = {}
      @bot_brains = {}
      @bot_next_act_at = 0.0
      @last_discard_seq = 0
      @snap_checked_for_discard_seq = 0
      @last_activity_at = Time.now.to_f

      host = @engine.players.first
      issue_token(host[:id]) if host
    end

    def issue_token(player_id)
      token = SecureRandom.hex(16)
      @tokens_by_player[player_id] = token
      @players_by_token[token] = player_id
      token
    end

    def token_for(player_id)
      @tokens_by_player[player_id]
    end

    def player_id_for_token(token)
      return nil if token.nil? || token.empty?
      @players_by_token[token]
    end

    def attach_connection(player_id, conn)
      old = @conns_by_player[player_id]
      old.close if old && old != conn
      @conns_by_player[player_id] = conn
      conn.meta[:room_code] = @code
      conn.meta[:player_id] = player_id
      @engine.set_connected(player_id, true)
      touch!
    end

    def detach_connection(conn)
      pid = conn.meta[:player_id]
      return unless pid
      if @conns_by_player[pid] == conn
        @conns_by_player.delete(pid)
        @engine.set_connected(pid, false)
        touch!
        broadcast_state!
      end
    end

    def add_bot(actor_id)
      return { ok: false, error: 'Only the host can add bots' } unless actor_id == @engine.host_id
      used = @engine.players.map { |p| p[:name].downcase }
      bot_name = BOT_NAMES.find { |n| !used.include?("#{n.downcase} (bot)") && !used.include?(n.downcase) } || "Bot #{@engine.players.length + 1}"
      res = @engine.add_player(name: "#{bot_name} (Bot)", is_bot: true)
      if res[:ok]
        @bot_brains[res[:player][:id]] = BotBrain.new(res[:player][:id])
      end
      res
    end

    def remove_bot(actor_id, bot_id)
      return { ok: false, error: 'Only the host can remove bots' } unless actor_id == @engine.host_id
      p = @engine.find_player(bot_id)
      return { ok: false, error: 'Bot not found' } if p.nil? || !p[:is_bot]
      res = @engine.remove_player(bot_id)
      @bot_brains.delete(bot_id) if res[:ok]
      res
    end

    def ensure_bot_brain(player_id)
      @bot_brains[player_id] ||= BotBrain.new(player_id)
    end

    def human_connections_count
      @conns_by_player.values.count { |c| !c.closed? }
    end

    def touch!
      @last_activity_at = Time.now.to_f
    end

    def broadcast_state!
      @conns_by_player.each do |pid, conn|
        next if conn.closed?
        conn.send_json({
          type: 'state',
          state: @engine.state_for(pid)
        })
      end
    end

    def tick!(now)
      changed = false
      @mutex.synchronize do
        if @engine.tick!(now)
          changed = true
        end

        if @engine.phase == :playing || @engine.phase == :final_round
          delay = BOT_STEP_DELAYS[@engine.config[:bot_speed]] || 1.45

          top_seq = @engine.last_event ? @engine.last_event[:seq] : 0
          if @engine.last_event && %i[discard swap_drawn snap_match snap_match_opponent].include?(@engine.last_event[:type])
            if @last_discard_seq != top_seq
              @last_discard_seq = top_seq
              @bot_next_act_at = [now + delay, @bot_next_act_at].max
            end
          end

          if now >= @bot_next_act_at
            if @engine.snap_state
              claimer_id = @engine.snap_state[:claimer_id]
              brain = @bot_brains[claimer_id]
              if brain && brain.act_snap(@engine)
                @bot_next_act_at = now + (delay * 0.85)
                changed = true
              end
            else
              snap_triggered = false
              snap_wait = [delay + 0.9, 2.0].max
              if @snap_checked_for_discard_seq != @last_discard_seq && @engine.last_event && (now - @engine.last_event[:ts]) >= snap_wait
                @snap_checked_for_discard_seq = @last_discard_seq
                @bot_brains.values.shuffle.each do |brain|
                  brain.sync_round(@engine)
                  if brain.maybe_snap_claim(@engine)
                    @bot_next_act_at = now + (delay * 0.75)
                    snap_triggered = true
                    changed = true
                    break
                  end
                end
              end

              unless snap_triggered
                curr = @engine.current_player
                if curr && curr[:is_bot]
                  brain = @bot_brains[curr[:id]] || ensure_bot_brain(curr[:id])
                  was_turn_end = (@engine.turn_subphase == :turn_end)
                  if brain.act_turn(@engine)
                    @bot_next_act_at = now + (was_turn_end ? delay * 0.65 : delay)
                    changed = true
                  end
                end
              end
            end
          end
        end

        broadcast_state! if changed
      end
    end
  end

  class RoomManager
    CODE_CHARS = %w[A B C D E F G H J K L M N P Q R S T U V W X Y Z].freeze

    def initialize
      @rooms = {}
      @mutex = Mutex.new
      start_ticker!
    end

    def handle_api(method, path, _body)
      if method == 'GET' && path =~ %r{\A/api/rooms/([A-Za-z0-9]{4,8})\z}
        code = Regexp.last_match(1).upcase
        room = get_room(code)
        if room
          room.mutex.synchronize do
            return [200, {
              ok: true,
              exists: true,
              room_code: code,
              phase: room.engine.phase,
              player_count: room.engine.players.length,
              max_players: GameEngine::MAX_PLAYERS
            }]
          end
        else
          return [404, { ok: false, exists: false, error: 'Room not found' }]
        end
      end

      [404, { ok: false, error: 'Unknown API endpoint' }]
    end

    def handle_message(conn, raw_text)
      msg = JSON.parse(raw_text)
      action = msg['action'].to_s

      case action
      when 'create_room'
        handle_create_room(conn, msg)
      when 'quick_solo'
        handle_quick_solo(conn, msg)
      when 'join_room'
        handle_join_room(conn, msg)
      when 'ping'
        conn.send_json({ type: 'pong', ts: Time.now.to_f })
      else
        handle_room_action(conn, action, msg)
      end
    rescue JSON::ParserError
      conn.send_json({ type: 'error', message: 'Invalid JSON payload' })
    rescue StandardError => e
      warn "[RoomManager] Error handling message: #{e.class}: #{e.message}\n#{e.backtrace.first(5).join("\n")}"
      conn.send_json({ type: 'error', message: 'Unexpected server error' })
    end

    def handle_close(conn)
      code = conn.meta[:room_code]
      return unless code
      room = get_room(code)
      return unless room

      room.mutex.synchronize do
        room.detach_connection(conn)
      end
    end

    private

    def get_room(code)
      @mutex.synchronize { @rooms[code.to_s.upcase] }
    end

    def generate_code
      loop do
        code = Array.new(4) { CODE_CHARS.sample }.join
        return code unless @rooms.key?(code)
      end
    end

    def handle_create_room(conn, msg)
      name = msg['name'].to_s
      room = nil
      @mutex.synchronize do
        code = generate_code
        room = Room.new(code: code, host_name: name)
        @rooms[code] = room
      end

      room.mutex.synchronize do
        host = room.engine.players.first
        room.attach_connection(host[:id], conn)
        conn.send_json({
          type: 'joined',
          room_code: room.code,
          player_id: host[:id],
          session_token: room.token_for(host[:id]),
          state: room.engine.state_for(host[:id])
        })
      end
    end

    def handle_quick_solo(conn, msg)
      name = msg['name'].to_s
      bot_count = [[msg['bot_count'].to_i, 1].max, 5].min
      bot_count = 2 if msg['bot_count'].nil?

      room = nil
      @mutex.synchronize do
        code = generate_code
        room = Room.new(code: code, host_name: name)
        @rooms[code] = room
      end

      room.mutex.synchronize do
        host = room.engine.players.first
        bot_count.times { room.add_bot(host[:id]) }
        room.engine.start_game(host[:id])
        room.attach_connection(host[:id], conn)
        conn.send_json({
          type: 'joined',
          room_code: room.code,
          player_id: host[:id],
          session_token: room.token_for(host[:id]),
          state: room.engine.state_for(host[:id])
        })
      end
    end

    def handle_join_room(conn, msg)
      code = msg['room_code'].to_s.strip.upcase
      name = msg['name'].to_s
      token = msg['session_token'].to_s

      room = get_room(code)
      if room.nil?
        conn.send_json({ type: 'error', code: 'ROOM_NOT_FOUND', message: "Room #{code} not found. Check the code or create a new table." })
        return
      end

      room.mutex.synchronize do
        existing_pid = room.player_id_for_token(token)
        if existing_pid && room.engine.find_player(existing_pid)
          room.attach_connection(existing_pid, conn)
          conn.send_json({
            type: 'joined',
            room_code: room.code,
            player_id: existing_pid,
            session_token: room.token_for(existing_pid),
            state: room.engine.state_for(existing_pid)
          })
          room.broadcast_state!
          return
        end

        res = room.engine.add_player(name: name, is_bot: false)
        unless res[:ok]
          conn.send_json({ type: 'error', message: res[:error] })
          return
        end

        pid = res[:player][:id]
        new_token = room.issue_token(pid)
        room.attach_connection(pid, conn)
        conn.send_json({
          type: 'joined',
          room_code: room.code,
          player_id: pid,
          session_token: new_token,
          state: room.engine.state_for(pid)
        })
        room.broadcast_state!
      end
    end

    def handle_room_action(conn, action, msg)
      code = conn.meta[:room_code]
      pid = conn.meta[:player_id]
      room = code ? get_room(code) : nil
      if room.nil? || pid.nil?
        conn.send_json({ type: 'error', message: 'You are not in a room' })
        return
      end

      room.mutex.synchronize do
        room.touch!
        eng = room.engine
        res = case action
              when 'add_bot'
                room.add_bot(pid)
              when 'remove_bot'
                room.remove_bot(pid, msg['bot_id'])
              when 'update_config'
                eng.update_config(pid, msg['config'] || {})
              when 'start_game'
                eng.start_game(pid)
              when 'next_round'
                eng.start_next_round(pid)
              when 'restart_round'
                eng.restart_round(pid)
              when 'new_match'
                eng.new_match(pid)
              when 'return_to_lobby'
                eng.return_to_lobby(pid)
              when 'leave_room'
                leave_res = eng.remove_player(pid)
                if leave_res[:ok]
                  room.ensure_bot_brain(pid) if leave_res[:converted_to_bot]
                  room.detach_connection(conn)
                  conn.meta.delete(:room_code)
                  conn.meta.delete(:player_id)
                  conn.send_json({ type: 'left' })
                end
                leave_res
              when 'peek_ready'
                eng.mark_initial_peek_ready(pid)
              when 'draw_deck'
                eng.draw_from_deck(pid)
              when 'draw_discard'
                eng.draw_from_discard(pid)
              when 'discard_drawn'
                eng.discard_drawn(pid)
              when 'swap_drawn'
                eng.swap_drawn(pid, msg['slot_index'])
              when 'drag_deck_to_discard'
                d_res = eng.draw_from_deck(pid)
                d_res[:ok] && !d_res[:round_ended] ? eng.discard_drawn(pid) : d_res
              when 'drag_deck_to_slot'
                d_res = eng.draw_from_deck(pid)
                d_res[:ok] && !d_res[:round_ended] ? eng.swap_drawn(pid, msg['slot_index']) : d_res
              when 'drag_discard_to_slot'
                d_res = eng.draw_from_discard(pid)
                d_res[:ok] ? eng.swap_drawn(pid, msg['slot_index']) : d_res
              when 'call_kaboo'
                eng.call_kaboo(pid)
              when 'call_counter_kaboo'
                eng.call_counter_kaboo(pid)
              when 'end_turn'
                eng.end_turn_confirm(pid)
              when 'effect_skip'
                eng.effect_skip(pid)
              when 'effect_peek'
                eng.effect_peek(pid, msg['target_player_id'], msg['slot_index'])
              when 'effect_jack_swap'
                eng.effect_jack_swap(pid, msg['target1'], msg['target2'])
              when 'effect_queen_swap'
                eng.effect_queen_swap(pid, msg['own_slot'], msg['opp_player_id'], msg['opp_slot'])
              when 'effect_king_peek'
                eng.effect_king_peek(pid, msg['target1'], msg['target2'])
              when 'effect_king_decide'
                eng.effect_king_decide(pid, do_swap: !!msg['do_swap'])
              when 'effect_done'
                eng.effect_done(pid)
              when 'snap_claim'
                eng.claim_snap(pid)
              when 'snap_pick'
                eng.snap_pick_card(pid, msg['target_player_id'], msg['slot_index'])
              when 'snap_give'
                eng.snap_give_card(pid, msg['slot_index'])
              when 'snap_finish'
                eng.snap_finish(pid)
              else
                { ok: false, error: "Unknown action: #{action}" }
              end

        if res && !res[:ok]
          conn.send_json({ type: 'error', message: res[:error] })
        else
          room.broadcast_state!
        end
      end
    end

    def start_ticker!
      Thread.new do
        loop do
          sleep 0.35
          now = Time.now.to_f
          rooms_snapshot = @mutex.synchronize { @rooms.values.dup }
          rooms_snapshot.each do |room|
            begin
              room.tick!(now)
            rescue StandardError => e
              warn "[Ticker] Room #{room.code} error: #{e.class}: #{e.message}"
            end
          end

          @mutex.synchronize do
            @rooms.delete_if do |_code, room|
              room.human_connections_count == 0 && (now - room.last_activity_at) > 7200
            end
          end
        end
      end
    end
  end
end
