# frozen_string_literal: true

module BreakdownEngine
  class Users
    def initialize(event, start_date: nil, end_date: Time.now)
      @event = event
      @start_date = start_date
      @end_date = end_date
    end

    # Card spending by each of the organization's team members from its own
    # ledger, leaving out what they spent on card grants: a card charge's author
    # is the user who holds the card.
    def run
      positions = @event.organizer_positions.includes(:user).index_by(&:user_id)

      amounts = BreakdownEngine.card_charge_items(@event, start_date: @start_date, end_date: @end_date, include_card_grants: false)
                               .where(author_id: positions.keys)
                               .group(:author_id)
                               .sum("ledger_items.amount_cents")

      users = amounts.filter_map do |user_id, amount_cents|
        amount = -amount_cents.to_f / 100
        next unless amount > 0

        position = positions[user_id]
        { name: position.user.initial_name, truncated: position.user.initial_name, value: amount, position: }
      end

      users.sort_by! { |user| -user[:value] }
      users.first(11)
    end

  end
end
