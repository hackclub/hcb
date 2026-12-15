# frozen_string_literal: true

module HcbMcp
  module Tools
    class ListTransactionsMissingReceipts < BaseTool
      tool_name "list_transactions_missing_receipts"
      title "List transactions missing receipts"
      description <<~DESC.squish
        Lists transactions that still need a receipt, newest first. By default: charges on your own HCB cards,
        across all your organizations. Pass organization_id to see every transaction missing a receipt in one
        organization instead (including other members' charges). This is where the receipt workflow starts.
      DESC
      requires_scope "ledgers:read"
      annotations(**Schemas::READ_ONLY, title: "List transactions missing receipts")
      input_schema(
        properties: {
          organization_id: { type: "string", description: "Optional organization ID (org_…) or slug." },
          **PAGINATION_PROPERTIES,
        },
      )
      output_schema(Schemas.page_of(:transactions, Schemas::TRANSACTION))

      def call
        items =
          if arguments[:organization_id].present?
            event = find_organization(arguments[:organization_id])
            Ledger::Query.new({ "$and": [SetLedgerFilters::VISIBLE] }).execute(ledgers: [event.ledger]).missing_receipt
          else
            current_user.card_charges_missing_receipt.order(datetime: :desc, id: :desc)
          end

        rows, next_page = paginate(transaction_items(items))

        { transactions: rows.map { |item| Serializer.transaction(item) }, next_page: }
      end

    end
  end
end
