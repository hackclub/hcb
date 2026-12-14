# frozen_string_literal: true

module McpService
  module Tools
    class ListTransactions < Base
      DEFAULT_LIMIT = 25
      MAX_LIMIT = 100

      tool_name "list_transactions"
      title "List transactions"
      description <<~DESCRIPTION.squish
        Lists transactions, newest first (pending ones on top), from one organization or,
        without organization_id, from all of your organizations.
        Amounts are in cents: negative is money leaving the organization, positive is money coming in.
        Filter by memo text, date range, or transactions that are missing a receipt
        (missing_receipts: true finds every transaction that still needs one).
        Page through results with `offset`.
      DESCRIPTION
      input_schema(
        properties: {
          organization_id: { type: "string", description: "The organization's ID (org_...) or slug, from list_organizations. Leave out to search all of your organizations." },
          search: { type: "string", description: "Only transactions whose memo matches this text." },
          missing_receipts: { type: "boolean", description: "Only transactions that still need a receipt." },
          start_date: { type: "string", format: "date", description: "Only transactions on or after this date (YYYY-MM-DD)." },
          end_date: { type: "string", format: "date", description: "Only transactions on or before this date (YYYY-MM-DD)." },
          limit: { type: "integer", minimum: 1, maximum: MAX_LIMIT, description: "How many to return (default #{DEFAULT_LIMIT})." },
          offset: { type: "integer", minimum: 0, description: "How many to skip, for paging (default 0)." }
        }
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(context, organization_id: nil, search: nil, missing_receipts: false, start_date: nil, end_date: nil, limit: DEFAULT_LIMIT, offset: 0)
          if organization_id.present?
            event = find_organization!(organization_id)
            context.authorize!(event, :show_in_v4?)
            ledgers = [event.ledger]
          else
            # Every organization the user is on, as in list_organizations
            ledgers = Ledger.where(primary: true, event: context.user.events.not_hidden)
          end

          items = query(search:, missing_receipts:, start_date: parse_date(start_date), end_date: parse_date(end_date))
                  .execute(ledgers:)
                  .where.associated(:hcb_code)

          page = items.offset(offset).limit(limit + 1).to_a
          has_more = page.size > limit

          {
            organization: (Serializer.organization(event) if event),
            transactions: serialize_transactions(page.first(limit)),
            has_more:,
            next_offset: (offset + limit if has_more)
          }.compact
        end

        def query(search:, missing_receipts:, start_date:, end_date:)
          conditions = [SetLedgerFilters::VISIBLE]
          conditions << { memo: { "$search": search } } if search.present?
          conditions << { datetime: { "$gte": start_date } } if start_date
          # Whole-day inclusive end bound, as in the v4 API
          conditions << { datetime: { "$lt": end_date.next_day } } if end_date

          if missing_receipts
            conditions << { receipt_count: { "$eq": 0 } }
            conditions << { receipt_required: { "$eq": true } }
            conditions << { marked_no_or_lost_receipt_at: { "$eq": nil } }
          end

          Ledger::Query.new({ "$and": conditions })
        end

        def parse_date(value)
          return nil if value.blank?

          Date.iso8601(value)
        rescue Date::Error
          raise InvalidArgument, "#{value.inspect} isn't a date. Use YYYY-MM-DD."
        end

      end

    end
  end
end
