# frozen_string_literal: true

module HcbMcp
  module Tools
    class ListTransactions < BaseTool
      tool_name "list_transactions"
      title "Search transactions"
      description <<~DESC.squish
        Lists or searches an organization's transactions, newest first, whether or not they have receipts.
        Useful to find a transaction for an extra receipt (an itemized invoice, a tip slip) or one a receipt
        should match. Amount filters compare absolute values in cents.
      DESC
      requires_scope "ledgers:read"
      annotations(**Schemas::READ_ONLY, title: "Search transactions")
      input_schema(
        properties: {
          organization_id: { type: "string", description: "Organization ID (org_…) or slug." },
          search: { type: "string", description: "Search transaction memos (merchant names show up there)." },
          missing_receipts: { type: "boolean", description: "Only transactions still missing a receipt." },
          start_date: { type: "string", format: "date", description: "Earliest date (YYYY-MM-DD), inclusive." },
          end_date: { type: "string", format: "date", description: "Latest date (YYYY-MM-DD), inclusive." },
          min_amount_cents: { type: "integer", minimum: 0, description: "Smallest absolute amount, in cents." },
          max_amount_cents: { type: "integer", minimum: 0, description: "Largest absolute amount, in cents." },
          **PAGINATION_PROPERTIES,
        },
        required: ["organization_id"],
      )
      output_schema(Schemas.page_of(:transactions, Schemas::TRANSACTION))

      def call
        event = find_organization(arguments[:organization_id])
        rows, next_page = paginate(transaction_items(Ledger::Query.new({ "$and": filters }).execute(ledgers: [event.ledger])))

        { transactions: rows.map { |item| Serializer.transaction(item) }, next_page: }
      end

      private

      def filters
        query = [SetLedgerFilters::VISIBLE]

        query << { memo: { "$search": arguments[:search].to_s } } if arguments[:search].present?
        query << { receipt_count: { "$eq": 0 } } << { receipt_required: { "$eq": true } } << { marked_no_or_lost_receipt_at: { "$eq": nil } } if arguments[:missing_receipts]
        query << { datetime: { "$gte": date(:start_date) } } if arguments[:start_date].present?
        query << { datetime: { "$lt": date(:end_date).next_day } } if arguments[:end_date].present?

        if (minimum = arguments[:min_amount_cents]).present?
          query << { "$or": [{ amount_cents: { "$gte": minimum } }, { amount_cents: { "$lte": -minimum } }] }
        end
        if (maximum = arguments[:max_amount_cents]).present?
          query << { amount_cents: { "$lte": maximum, "$gte": -maximum } }
        end

        query
      end

      def date(key)
        Date.iso8601(arguments[key].to_s)
      rescue Date::Error
        raise Error, "#{key} must be a date like 2026-06-02"
      end

    end
  end
end
