# frozen_string_literal: true

module BreakdownEngine
  # Where a user's card spending went: net spending on the cards in their name,
  # split by the organization card or grant card it was charged to, largest
  # first. Refunds net out, as in the organization breakdowns.
  class Sources
    LIMIT = 6

    Row = Struct.new(:event, :card_grant, :amount_cents, keyword_init: true) do
      def name = card_grant ? (card_grant.purpose.presence || "Grant from #{event.name}") : event.name
      def grant? = card_grant.present?
    end

    def initialize(user, start_date: nil, end_date: Time.now)
      @user = user
      @start_date = start_date
      @end_date = end_date
    end

    def run
      rows = BreakdownEngine.card_charge_items(@user, start_date: @start_date, end_date: @end_date)
                            .group(Arel.sql("COALESCE(ledgers.event_id, card_grants.event_id)"), "ledgers.card_grant_id")
                            .having("SUM(ledger_items.amount_cents) < 0")
                            .order(Arel.sql("SUM(ledger_items.amount_cents) ASC"))
                            .pluck(Arel.sql("COALESCE(ledgers.event_id, card_grants.event_id)"), "ledgers.card_grant_id", Arel.sql("SUM(ledger_items.amount_cents)"))

      events = Event.where(id: rows.map(&:first)).with_attached_logo.index_by(&:id)
      card_grants = CardGrant.where(id: rows.filter_map(&:second)).index_by(&:id)

      rows.filter_map do |event_id, card_grant_id, amount_cents|
        event = events[event_id]
        next unless event

        Row.new(event:, card_grant: card_grants[card_grant_id], amount_cents: -amount_cents)
      end
    end

  end
end
