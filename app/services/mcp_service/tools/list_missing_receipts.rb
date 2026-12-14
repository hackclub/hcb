# frozen_string_literal: true

module McpService
  module Tools
    class ListMissingReceipts < Base
      DEFAULT_LIMIT = 25
      MAX_LIMIT = 100

      tool_name "list_missing_receipts"
      title "List card charges missing receipts"
      description <<~DESCRIPTION.squish
        Lists your own card charges, across all your organizations, that still need a receipt from you, newest first.
        For every transaction missing a receipt in your organizations (not just your card charges),
        use list_transactions with its missing-receipts query. Upload a receipt with upload_receipt.
      DESCRIPTION
      input_schema(
        properties: {
          limit: { type: "integer", minimum: 1, maximum: MAX_LIMIT, description: "How many to return (default #{DEFAULT_LIMIT})." },
          offset: { type: "integer", minimum: 0, description: "How many to skip, for paging (default 0)." }
        }
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(context, limit: DEFAULT_LIMIT, offset: 0)
          items = context.user.card_charges_missing_receipt
                         .where.associated(:hcb_code)
                         .includes(:hcb_code, :tags, primary_ledger: [:event, { card_grant: :event }])
                         .order(datetime: :desc, id: :desc)

          page = items.offset(offset).limit(limit + 1).to_a
          has_more = page.size > limit

          {
            transactions: serialize_transactions(page.first(limit)),
            has_more:,
            next_offset: (offset + limit if has_more)
          }.compact
        end

      end

    end
  end
end
