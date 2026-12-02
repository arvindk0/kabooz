# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../lib/cards'
require_relative '../lib/engine'
require_relative '../lib/bot'

class KaboozEngineTest < Minitest::Test
  def c(rank, suit = 'spades', id = nil)
    @cid = (@cid || 0) + 1
    { id: id || "t#{@cid}", rank: rank, suit: suit }
  end

  def setup_two_player_game(deck)
    eng = Kabooz::GameEngine.new(room_code: 'TEST', host_name: 'Alice')
    eng.add_player(name: 'Bob')
    p1 = eng.players[0][:id]
    p2 = eng.players[1][:id]
    res = eng.start_game(p1, custom_deck: deck)
    assert res[:ok], res[:error]
    [eng, p1, p2]
  end

  def finish_peek(eng)
    eng.players.each { |p| eng.mark_initial_peek_ready(p[:id]) }
    assert_equal :playing, eng.phase
  end

  def test_card_point_values
    assert_equal 1, Kabooz::Cards.point_value(c('A', 'spades'))
    assert_equal 5, Kabooz::Cards.point_value(c('5', 'hearts'))
    assert_equal 10, Kabooz::Cards.point_value(c('10', 'clubs'))
    assert_equal 10, Kabooz::Cards.point_value(c('J', 'diamonds'))
    assert_equal 10, Kabooz::Cards.point_value(c('Q', 'hearts'))
    assert_equal 10, Kabooz::Cards.point_value(c('K', 'spades'))
    assert_equal 10, Kabooz::Cards.point_value(c('K', 'clubs'))
    assert_equal(-1, Kabooz::Cards.point_value(c('K', 'hearts')))
    assert_equal(-1, Kabooz::Cards.point_value(c('K', 'diamonds')))
    assert_equal(-2, Kabooz::Cards.point_value(c('JOKER', 'red')))
  end

  def test_initial_peek_and_hidden_info_sanitization
    deck = [
      c('2'), c('3'), c('4'), c('5'), # Alice
      c('6'), c('7'), c('8'), c('9'), # Bob
      c('A'), c('10'), c('J')         # starter + draw pile
    ]
    eng, p1, p2 = setup_two_player_game(deck)
    assert_equal :initial_peek, eng.phase

    s1 = eng.state_for(p1)
    alice_cards = s1[:players][0][:cards]
    bob_cards = s1[:players][1][:cards]

    # Alice sees her bottom 2 cards (slots 2 and 3), not top 2 (slots 0 and 1)
    assert alice_cards[0][:hidden]
    assert alice_cards[1][:hidden]
    assert_equal '4', alice_cards[2][:rank]
    assert_equal '5', alice_cards[3][:rank]
    # Alice cannot see any of Bob's cards
    assert bob_cards.all? { |card| card[:hidden] && !card.key?(:rank) }

    finish_peek(eng)

    # After peek, all table cards are hidden
    s1_after = eng.state_for(p1)
    assert s1_after[:players][0][:cards].all? { |card| card[:hidden] }

    # Alice draws from deck: stays BLIND (hidden even for Alice!)
    eng.draw_from_deck(p1)
    assert eng.state_for(p1)[:drawn_card][:hidden]
    refute eng.state_for(p1)[:drawn_card].key?(:rank)
    assert eng.state_for(p2)[:drawn_card][:hidden]
    refute eng.state_for(p2)[:drawn_card].key?(:rank)

    # Discard directly reveals it on top of discard pile
    eng.discard_drawn(p1)
    assert_equal '10', eng.state_for(p1)[:top_discard][:rank]
    assert_equal :deck, eng.last_event[:source]

    # Bob takes face-up 10 from discard pile (visible to everyone)
    eng.effect_skip(p1)
    assert_equal :turn_end, eng.turn_subphase
    assert eng.end_turn_confirm(p1)[:ok]
    eng.draw_from_discard(p2)
    assert_equal '10', eng.state_for(p2)[:drawn_card][:rank]
    assert_equal '10', eng.state_for(p1)[:drawn_card][:rank]
  end

  def test_mid_game_restart_new_match_and_return_to_lobby
    deck = Kabooz::Cards.build_deck
    eng, p1, _p2 = setup_two_player_game(deck)
    finish_peek(eng)

    assert eng.restart_round(p1)[:ok]
    assert_equal :initial_peek, eng.phase
    assert_equal 1, eng.round_number

    eng.players[0][:total_score] = 42
    assert eng.new_match(p1)[:ok]
    assert_equal :initial_peek, eng.phase
    assert_equal 1, eng.round_number
    assert_equal 0, eng.players[0][:total_score]

    assert eng.return_to_lobby(p1)[:ok]
    assert_equal :lobby, eng.phase
    assert_equal 0, eng.round_number
  end

  def test_draw_from_deck_swap_triggers_flipped_card_power_including_red_king
    deck = [
      c('K', 'hearts'), c('2'), c('3'), c('4'), # Alice (slot 0 is Red King!)
      c('5'), c('6'), c('7'), c('8'),           # Bob
      c('A'),                                   # starter discard
      c('2', 'hearts'), c('9')                  # draw pile
    ]
    eng, p1, p2 = setup_two_player_game(deck)
    finish_peek(eng)

    # Alice draws 2♥ from deck and swaps it into slot 0, flipping out K♥!
    assert eng.draw_from_deck(p1)[:ok]
    res = eng.swap_drawn(p1, 0)
    assert res[:ok]
    assert_equal :king_peek_swap, res[:effect]
    assert_equal :effect, eng.turn_subphase

    # Alice inspects Alice slot 1 (2♠) and Bob slot 0 (5♠), then decides to SWAP
    peek_res = eng.effect_king_peek(p1, { player_id: p1, slot_index: 1 }, { player_id: p2, slot_index: 0 })
    assert peek_res[:ok]
    assert_equal '2', peek_res[:cards][0][:rank]
    assert_equal '5', peek_res[:cards][1][:rank]

    # Bob should NOT see the revealed King cards
    assert_empty eng.state_for(p2)[:pending_effect][:revealed]
    assert_equal 2, eng.state_for(p1)[:pending_effect][:revealed].length

    decide_res = eng.effect_king_decide(p1, do_swap: true)
    assert decide_res[:ok]
    assert_equal '5', eng.players[0][:cards][1][:rank]
    assert_equal '2', eng.players[1][:cards][0][:rank]
    assert_includes eng.last_event[:message], 'SWAPPED'
    assert_equal :turn_end, eng.turn_subphase
    assert eng.end_turn_confirm(p1)[:ok]
    assert_equal p2, eng.current_player[:id]
  end

  def test_draw_from_discard_swap_triggers_discarded_card_power_and_post_turn_kaboo
    # Exact user scenario: take 7 from discard, swap out blind 9 -> triggers 9's peek_opponent!
    # Then swap blind deck card over that 7 -> triggers 7's peek_own! Then call KABOO at turn_end!
    deck = [
      c('9', 'spades'), c('A'), c('K', 'hearts'), c('A', 'clubs'), # Alice slot 0 is 9
      c('5'), c('6'), c('2'), c('8'),                              # Bob
      c('7', 'hearts'),                                            # starter discard = 7♥
      c('3'), c('A', 'diamonds')                                   # draw pile (Bob draws 3, Alice draws A♦)
    ]
    eng, p1, p2 = setup_two_player_game(deck)
    finish_peek(eng)

    assert eng.draw_from_discard(p1)[:ok]
    refute eng.discard_drawn(p1)[:ok]

    # Swap 7♥ into slot 0 -> discards 9♠ -> MUST trigger peek_opponent!
    res = eng.swap_drawn(p1, 0)
    assert res[:ok]
    assert_equal :peek_opponent, res[:effect]
    assert_equal :effect, eng.turn_subphase

    assert eng.effect_peek(p1, p2, 0)[:ok]
    assert eng.effect_done(p1)[:ok]
    assert_equal :turn_end, eng.turn_subphase
    assert eng.end_turn_confirm(p1)[:ok]
    assert_equal p2, eng.current_player[:id]

    # Bob plays a simple turn and ends turn
    assert eng.draw_from_deck(p2)[:ok]
    assert eng.discard_drawn(p2)[:ok] # 3 (no effect)
    assert_equal :turn_end, eng.turn_subphase
    assert eng.end_turn_confirm(p2)[:ok]
    assert_equal p1, eng.current_player[:id]

    # Alice draws blind A♦ from deck and swaps it over slot 0 (which holds 7♥!) -> MUST trigger peek_own!
    assert eng.draw_from_deck(p1)[:ok]
    res2 = eng.swap_drawn(p1, 0)
    assert res2[:ok]
    assert_equal :peek_own, res2[:effect]
    assert eng.effect_peek(p1, p1, 0)[:ok]
    assert eng.effect_done(p1)[:ok]

    # Now at :turn_end, Alice has 1+1-1+1 = 2 pts and calls KABOO AFTER playing her turn!
    assert_equal :turn_end, eng.turn_subphase
    assert eng.call_kaboo(p1)[:ok]
    assert_equal :final_round, eng.phase
    assert_equal p2, eng.current_player[:id]
  end

  def test_queen_swap_reveals_received_card_and_jack_blind_swaps
    deck = [
      c('2'), c('3'), c('4'), c('5'), # Alice
      c('6'), c('9'), c('A'), c('8'), # Bob
      c('3', 'hearts'),               # starter
      c('Q', 'diamonds'),             # Alice draws Queen
      c('J', 'clubs')                 # Bob draws Jack
    ]
    eng, p1, p2 = setup_two_player_game(deck)
    finish_peek(eng)

    # Alice draws Queen and discards it -> queen_swap
    eng.draw_from_deck(p1)
    res = eng.discard_drawn(p1)
    assert_equal :queen_swap, res[:effect]

    qres = eng.effect_queen_swap(p1, 0, p2, 2) # Alice slot 0 (2) <-> Bob slot 2 (A)
    assert qres[:ok]
    assert_equal 'A', qres[:received][:rank]
    assert_equal 'A', eng.players[0][:cards][0][:rank]
    assert_equal '2', eng.players[1][:cards][2][:rank]
    assert_equal 'A', eng.state_for(p1)[:pending_effect][:revealed][0][:card][:rank]
    assert_empty eng.state_for(p2)[:pending_effect][:revealed]

    assert eng.effect_done(p1)[:ok]
    assert_equal :turn_end, eng.turn_subphase
    assert eng.end_turn_confirm(p1)[:ok]
    assert_equal p2, eng.current_player[:id]

    # Bob draws Jack and discards it -> jack_swap
    eng.draw_from_deck(p2)
    jres = eng.discard_drawn(p2)
    assert_equal :jack_swap, jres[:effect]

    assert eng.effect_jack_swap(p2, { player_id: p1, slot_index: 3 }, { player_id: p2, slot_index: 0 })[:ok]
    assert_equal '6', eng.players[0][:cards][3][:rank]
    assert_equal '5', eng.players[1][:cards][0][:rank]
    assert_equal :turn_end, eng.turn_subphase
    assert eng.end_turn_confirm(p2)[:ok]
    assert_equal p1, eng.current_player[:id]
  end

  def test_snap_match_own_opponent_give_and_penalty_on_miss
    deck = [
      c('5', 'spades'), c('2'), c('3'), c('4'), # Alice (slot 0 matches starter 5!)
      c('5', 'hearts'), c('6'), c('7'), c('8'), # Bob (slot 0 also matches 5!)
      c('5', 'clubs'),                          # starter discard = 5♣
      c('9', 'spades'), c('10', 'spades')       # draw pile
    ]
    eng, p1, p2 = setup_two_player_game(deck)
    finish_peek(eng)

    # Bob claims snap first!
    assert eng.claim_snap(p2)[:ok]
    # Alice cannot claim while Bob holds snap
    refute eng.claim_snap(p1)[:ok]

    # Bob snaps Alice's 5♠ (opponent card!)
    res = eng.snap_pick_card(p2, p1, 0)
    assert res[:ok]
    assert res[:matched]
    assert res[:must_give_card]

    # Bob gives his slot 3 (8♠) to Alice's slot 0
    assert eng.snap_give_card(p2, 3)[:ok]
    assert_equal '8', eng.players[0][:cards][0][:rank]
    assert_nil eng.players[1][:cards][3]

    # Bob also snaps his own 5♥ in the same tap!
    res2 = eng.snap_pick_card(p2, p2, 0)
    assert res2[:ok]
    assert res2[:matched]
    assert_nil eng.players[1][:cards][0]

    # Bob clicks Done Matching -> no penalty!
    assert eng.snap_finish(p2)[:ok]
    assert_equal 2, eng.active_card_count(eng.players[1])

    # Now Alice taps and picks a wrong card (her slot 1 = 2♠, doesn't match 5♥)
    assert eng.claim_snap(p1)[:ok]
    miss = eng.snap_pick_card(p1, p1, 1)
    assert miss[:ok]
    refute miss[:matched]
    assert miss[:penalty]
    # Alice now has 5 cards (original 4 + 1 penalty card)
    assert_equal 5, eng.active_card_count(eng.players[0])
  end

  def test_kaboo_caller_wins_under_3_loses_ties_and_loses_over_3
    # Case 1: Caller has 2 pts, opponent has 5 pts -> caller wins (0 pts)
    deck1 = [
      c('A'), c('A', 'hearts'), c('K', 'hearts'), c('A', 'clubs'), # Alice = 1+1-1+1 = 2
      c('2'), c('A', 'diamonds'), c('A', 'spades'), c('A', 'hearts'), # Bob = 5
      c('6'), c('7'), c('8')
    ]
    eng, p1, p2 = setup_two_player_game(deck1)
    finish_peek(eng)

    assert eng.call_kaboo(p1)[:ok]
    assert_equal :final_round, eng.phase
    assert eng.players[0][:locked]

    # Bob cannot peek/snap Alice's locked cards!
    eng.draw_from_deck(p2) # draws 7
    eng.discard_drawn(p2)  # peek_own
    eng.effect_skip(p2)

    assert_equal :round_over, eng.phase
    assert eng.last_round_summary[:kaboo_caller_succeeded]
    r_alice = eng.last_round_summary[:results].find { |r| r[:player_id] == p1 }
    r_bob = eng.last_round_summary[:results].find { |r| r[:player_id] == p2 }
    assert_equal 0, r_alice[:round_points]
    assert_equal 5, r_bob[:round_points]

    # Case 2: Tie at 2 points -> Caller LOSES ties (gets 2 + 20 = 22), Bob gets 0!
    deck2 = [
      c('A'), c('A', 'hearts'), c('K', 'hearts'), c('A', 'clubs'), # Alice = 2
      c('A', 'diamonds'), c('A', 'spades'), c('K', 'diamonds'), c('A', 'hearts'), # Bob = 2
      c('6'), c('4'), c('8')
    ]
    eng2, a2, b2 = setup_two_player_game(deck2)
    finish_peek(eng2)
    eng2.call_kaboo(a2)
    eng2.draw_from_deck(b2)
    eng2.discard_drawn(b2) # 4 (no effect) -> ends round

    assert_equal :round_over, eng2.phase
    refute eng2.last_round_summary[:kaboo_caller_succeeded]
    ra2 = eng2.last_round_summary[:results].find { |r| r[:player_id] == a2 }
    rb2 = eng2.last_round_summary[:results].find { |r| r[:player_id] == b2 }
    assert_equal 22, ra2[:round_points]
    assert_equal 0, rb2[:round_points]

    # Case 3: Caller has 4 points (> 3) even though opponent has 10 -> Caller FAILS (gets 4 + 20 = 24), Bob gets 0!
    deck3 = [
      c('A'), c('A'), c('A'), c('A'), # Alice = 4 (> 3!)
      c('2'), c('2'), c('3'), c('3'), # Bob = 10
      c('6'), c('4'), c('8')
    ]
    eng3, a3, b3 = setup_two_player_game(deck3)
    finish_peek(eng3)
    eng3.call_kaboo(a3)
    eng3.draw_from_deck(b3)
    eng3.discard_drawn(b3)

    assert_equal :round_over, eng3.phase
    refute eng3.last_round_summary[:kaboo_caller_succeeded]
    ra3 = eng3.last_round_summary[:results].find { |r| r[:player_id] == a3 }
    rb3 = eng3.last_round_summary[:results].find { |r| r[:player_id] == b3 }
    assert_equal 24, ra3[:round_points]
    assert_equal 0, rb3[:round_points]
  end

  def test_counter_kaboo_and_auto_kaboo
    # Counter-Kaboo wins!
    deck = [
      c('A'), c('A'), c('A'), c('K', 'hearts'), # Alice = 2
      c('K', 'hearts'), c('K', 'diamonds'), c('A'), c('A'), # Bob = 0
      c('6'), c('4')
    ]
    eng, p1, p2 = setup_two_player_game(deck)
    finish_peek(eng)

    assert eng.call_kaboo(p1)[:ok]
    assert eng.call_counter_kaboo(p2)[:ok]
    assert_equal :round_over, eng.phase

    ra = eng.last_round_summary[:results].find { |r| r[:player_id] == p1 }
    rb = eng.last_round_summary[:results].find { |r| r[:player_id] == p2 }
    assert_equal 22, ra[:round_points]
    assert_equal 0, rb[:round_points]

    # Auto-Kaboo when clearing last card via snap!
    deck2 = [
      c('5', 'spades'), c('5', 'hearts'), c('5', 'diamonds'), c('5', 'clubs'), # Alice has four 5s
      c('9'), c('9'), c('9'), c('9'), # Bob
      c('5', 'spades'), # starter discard = 5
      c('4')
    ]
    eng2, a2, b2 = setup_two_player_game(deck2)
    finish_peek(eng2)

    assert eng2.claim_snap(a2)[:ok]
    assert eng2.snap_pick_card(a2, a2, 0)[:ok]
    assert eng2.snap_pick_card(a2, a2, 1)[:ok]
    assert eng2.snap_pick_card(a2, a2, 2)[:ok]
    final_snap = eng2.snap_pick_card(a2, a2, 3)
    assert final_snap[:auto_kaboo]
    assert_equal :final_round, eng2.phase
    assert_equal a2, eng2.kaboo_caller_id
    assert_equal b2, eng2.current_player[:id]
  end

  def test_four_bots_play_complete_round_without_error
    eng = Kabooz::GameEngine.new(room_code: 'BOTS', host_name: 'Host')
    eng.add_player(name: 'Nova (Bot)', is_bot: true)
    eng.add_player(name: 'Pixel (Bot)', is_bot: true)
    eng.add_player(name: 'Kai (Bot)', is_bot: true)
    host_id = eng.players[0][:id]

    assert eng.start_game(host_id)[:ok]
    eng.mark_initial_peek_ready(host_id)
    assert_equal :playing, eng.phase

    brains = {}
    eng.players.each { |p| brains[p[:id]] = Kabooz::BotBrain.new(p[:id]) }

    steps = 0
    while (eng.phase == :playing || eng.phase == :final_round) && steps < 400
      steps += 1
      if eng.snap_state
        brains[eng.snap_state[:claimer_id]].act_snap(eng)
      else
        curr_id = eng.current_player[:id]
        brains[curr_id].act_turn(eng)
      end
    end

    assert(eng.phase == :round_over || eng.phase == :match_over, "Expected round to finish within 400 steps, still in #{eng.phase}")
    refute_nil eng.last_round_summary
  end

  def test_auto_end_turn_timer_negative_winner_score_and_default_jokers
    # 1. Default deck includes 2 Jokers (54 total cards: 8 dealt + 1 discard + 45 draw pile)
    eng_default = Kabooz::GameEngine.new(room_code: 'JKRS', host_name: 'Alice')
    eng_default.add_player(name: 'Bob')
    assert eng_default.config[:include_jokers]
    assert eng_default.start_game(eng_default.players[0][:id])[:ok]
    all_cards = eng_default.players.flat_map { |p| p[:cards] } + eng_default.draw_pile + eng_default.discard_pile
    assert_equal 54, all_cards.length
    assert_equal 2, all_cards.count { |card| card[:rank] == 'JOKER' }

    # 2. 3s auto-end-turn timer + negative hand total (-2) preserved on winner's total score!
    deck = [
      c('K', 'hearts'), c('K', 'diamonds'), c('JOKER', 'red'), c('JOKER', 'black'), # Alice = -1 + -1 + 0 + 0 = -2!
      c('2'), c('3'), c('4'), c('5'),                                               # Bob = 14
      c('6'), c('4'), c('3')                                                        # starter + draw pile
    ]
    eng, p1, p2 = setup_two_player_game(deck)
    finish_peek(eng)

    # Alice plays turn (discards 4 -> enters :turn_end with 3s auto timer)
    eng.draw_from_deck(p1)
    eng.discard_drawn(p1)
    assert_equal :turn_end, eng.turn_subphase

    # Advancing time past 3.5s auto-ends Alice's turn to Bob!
    assert eng.tick!(Time.now.to_f + 4.0)
    assert_equal p2, eng.current_player[:id]
    assert_equal :turn_start, eng.turn_subphase

    # Bob discards 3 and ends turn -> back to Alice
    eng.draw_from_deck(p2)
    eng.discard_drawn(p2)
    assert eng.tick!(Time.now.to_f + 4.0)
    assert_equal p1, eng.current_player[:id]

    # Alice calls KABOO and wins with -6 points (-1 + -1 + -2 + -2) -> round_points & total_score MUST be -6!
    assert eng.call_kaboo(p1)[:ok]
    eng.draw_from_discard(p2)
    eng.swap_drawn(p2, 0) # final round ends
    assert_equal :round_over, eng.phase

    ra = eng.last_round_summary[:results].find { |r| r[:player_id] == p1 }
    assert_equal(-6, ra[:hand_points])
    assert_equal(-6, ra[:round_points])
    assert_equal(-6, ra[:total_score])
  end
end
