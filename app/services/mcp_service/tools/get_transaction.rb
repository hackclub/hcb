# frozen_string_literal: true

module McpService
  module Tools
    class GetTransaction < Base
      tool_name "get_transaction"
      title "Get transaction"
      description "Gets one transaction by its ID (lit_...): whether it has a receipt (has_receipt, missing_receipt), the receipts attached to it and, for a card charge, the last four digits of the card it was made on (card.last4)."
      input_schema(
        properties: {
          transaction_id: { type: "string", description: "The transaction's ID (lit_...). txn_... IDs still work but are deprecated." }
        },
        required: ["transaction_id"]
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(context, transaction_id:)
          item = find_transaction!(transaction_id)
          context.authorize!(item, :show?)

          transaction = Serializer.transaction(item)
          # A charge on a card grant's card is authored by the grant's recipient
          transaction[:author]&.delete(:slug) unless show_grant_recipient_slug?(context, item.primary_ledger&.card_grant)

          transaction.merge(
            receipts: item.receipts.with_attached_file.map { |receipt| Serializer.receipt(receipt) }
          )
        end

      end

    end
  end
end
