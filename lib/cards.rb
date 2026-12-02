# frozen_string_literal: true

module Kabooz
  module Cards
    SUITS = %w[spades hearts diamonds clubs].freeze
    RANKS = %w[A 2 3 4 5 6 7 8 9 10 J Q K].freeze

    RED_SUITS = %w[hearts diamonds].freeze

    EFFECT_BY_RANK = {
      '7' => :peek_own,
      '8' => :peek_own,
      '9' => :peek_opponent,
      '10' => :peek_opponent,
      'J' => :jack_swap,
      'Q' => :queen_swap,
      'K' => :king_peek_swap
    }.freeze

    def self.point_value(card)
      return 0 if card.nil?
      rank = card[:rank]
      suit = card[:suit]

      case rank
      when 'JOKER' then -2
      when 'A' then 1
      when '2', '3', '4', '5', '6', '7', '8', '9', '10' then rank.to_i
      when 'J', 'Q' then 10
      when 'K'
        RED_SUITS.include?(suit) ? -1 : 10
      else
        0
      end
    end

    def self.effect_for(card)
      return nil if card.nil?
      EFFECT_BY_RANK[card[:rank]]
    end

    def self.match_key(card)
      return nil if card.nil?
      card[:rank]
    end

    def self.red?(card)
      return false if card.nil?
      return card[:suit] == 'red' if card[:rank] == 'JOKER'
      RED_SUITS.include?(card[:suit])
    end

    def self.build_deck(include_jokers: false)
      deck = []
      id_counter = 1

      SUITS.each do |suit|
        RANKS.each do |rank|
          deck << {
            id: "c#{id_counter}",
            rank: rank,
            suit: suit
          }
          id_counter += 1
        end
      end

      if include_jokers
        deck << { id: "c#{id_counter}", rank: 'JOKER', suit: 'red' }
        id_counter += 1
        deck << { id: "c#{id_counter}", rank: 'JOKER', suit: 'black' }
      end

      deck
    end

    def self.label(card)
      return 'Card' if card.nil?
      return (card[:suit] == 'red' ? 'Red Joker' : 'Black Joker') if card[:rank] == 'JOKER'

      suit_sym = {
        'spades' => '♠',
        'hearts' => '♥',
        'diamonds' => '♦',
        'clubs' => '♣'
      }[card[:suit]] || ''
      "#{card[:rank]}#{suit_sym}"
    end
  end
end
