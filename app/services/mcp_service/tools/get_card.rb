# frozen_string_literal: true

module McpService
  module Tools
    class GetCard < Base
      DEFAULT_TRANSACTIONS_LIMIT = 10
      MAX_TRANSACTIONS_LIMIT = 100

      tool_name "get_card"
      title "Get card"
      description <<~DESCRIPTION.squish
        Gets one HCB card by its ID (crd_..., from list_cards): its status, cardholder and organization,
        how much it has spent in total (total_spent_cents, all time), the money behind it
        (balance_available_cents: its card grant's balance, or the organization's balance capped by the
        cardholder's spending control) and its transactions, newest first (pending ones on top),
        including declined charges. Amounts are in cents.
        Only a card whose status is active can spend, whatever balance_available_cents says,
        and spending_limit_cents, when there is one, limits it further.
        Page through the card's transactions with `transactions_offset`; list_transactions can't filter by card.
        Card numbers, CVCs and expiry dates are never shown.
      DESCRIPTION
      input_schema(
        properties: {
          card_id: { type: "string", description: "The card's ID (crd_...), from list_cards." },
          transactions_limit: { type: "integer", minimum: 0, maximum: MAX_TRANSACTIONS_LIMIT, description: "How many of the card's transactions to return (default #{DEFAULT_TRANSACTIONS_LIMIT})." },
          transactions_offset: { type: "integer", minimum: 0, description: "How many of the card's transactions to skip, for paging (default 0)." }
        },
        required: ["card_id"]
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(context, card_id:, transactions_limit: DEFAULT_TRANSACTIONS_LIMIT, transactions_offset: 0)
          card = StripeCard.includes(:card_grant, :event, :user).find_by_public_id!(card_id)
          context.authorize!(card, :view_card_page?)

          serialize_card(context, card).merge(
            total_spent_cents: card.total_spent,
            balance_available_cents: card.balance_available,
            **(transactions(card, limit: transactions_limit, offset: transactions_offset) if context.allowed_to?(card, :transactions?)).to_h
          )
        end

        # The card's charges as its page lists them (StripeCard#ledger_items),
        # shown to whoever v4's stripe_cards#transactions shows them to.
        def transactions(card, limit:, offset:)
          page = card.ledger_items
                     .where.associated(:hcb_code)
                     .preload(canonical_transactions: :category, canonical_pending_transactions: :category)
                     .offset(offset).limit(limit + 1).to_a
          has_more = page.size > limit

          {
            # Each one's author is the cardholder, who's already named above
            transactions: serialize_transactions(page.first(limit)).map { |transaction| transaction.except(:author) },
            transactions_has_more: has_more,
            transactions_next_offset: (offset + limit if has_more)
          }.compact
        end

      end

    end
  end
end
