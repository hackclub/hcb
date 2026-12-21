# frozen_string_literal: true

module McpService
  module Tools
    class ListTransactions < Base
      DEFAULT_LIMIT = 25
      MAX_LIMIT = 100

      # Every status a listed transaction can have. An intended item has no
      # transactions yet, which Ledger::Query#execute leaves out, and a released
      # card charge always comes to $0, which SetLedgerFilters::VISIBLE leaves out.
      STATUSES = (Ledger::Item.statuses.keys - %w[intended released]).freeze

      tool_name "list_transactions"
      title "List transactions"
      description <<~DESCRIPTION.squish
        Lists transactions, newest first (pending ones on top), from one organization or,
        without organization_id, from all of your organizations.
        Amounts are in cents: negative is money leaving the organization, positive is money coming in.
        $0 transactions are only listed when pending, settled or reversed, so most declined card charges aren't.
        Filter with `query`, a MongoDB-style filter. Fields: memo, amount_cents, datetime,
        status (#{STATUSES.join(", ")}), receipt_required, receipt_count, marked_no_or_lost_receipt_at,
        type (#{QueryTranslator::TYPES.keys.join(", ")}; $eq or $in), author (a user's slug),
        tag (a tag's id, tag_...), category (a category's slug) and merchant (a merchant's id, from a card charge).
        Values for type, author, tag, category and merchant come from a transaction's type, author, tags, category and merchant,
        and all but type from list_filter_values. tag, category and merchant only support $eq, so put several values in an $or.
        Operators: $eq, $ne, $gt, $gte, $lt, $lte, $in, $nin, $not, $and, $or, $nor, and
        $search (full-text, memo only). Dates are ISO 8601.
        Example: {"$and": [{"memo": {"$search": "pizza"}}, {"amount_cents": {"$lt": -10000}}, {"datetime": {"$gte": "2026-01-01"}}]}.
        Missing receipts: {"receipt_required": true, "receipt_count": 0, "marked_no_or_lost_receipt_at": null}.
        Page through results with `offset`.
        `summary` totals every matching transaction, not just this page: count, total_cents (net),
        incoming_cents and outgoing_cents (negative). To answer "how much" questions, use it (or group_by)
        instead of adding up pages; set limit to 0 to get only the totals.
        group_by (#{TransactionSummary::GROUP_BYS.join(", ")}) also returns `groups`, the same totals per group,
        biggest first (months oldest first, as YYYY-MM in UTC), at most #{TransactionSummary::MAX_GROUPS}.
        A group's `key` is the value the matching filter takes (null for uncategorized, untagged, no author or not a card charge).
        A transaction with several tags counts toward each of them, so tag groups can add up to more than the summary.
      DESCRIPTION
      input_schema(
        properties: {
          organization_id: { type: "string", description: "The organization's ID (org_...) or slug, from list_organizations. Leave out to search all of your organizations." },
          query: { type: "object", description: "A MongoDB-style filter (see the tool description). Leave out for every transaction." },
          limit: { type: "integer", minimum: 0, maximum: MAX_LIMIT, description: "How many to return (default #{DEFAULT_LIMIT}). 0 returns only the summary (and groups)." },
          offset: { type: "integer", minimum: 0, description: "How many to skip, for paging (default 0)." },
          group_by: { type: "string", enum: TransactionSummary::GROUP_BYS, description: "Also total the matching transactions per category, tag, author, merchant, type or month." }
        }
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(context, organization_id: nil, query: nil, limit: DEFAULT_LIMIT, offset: 0, group_by: nil)
          if organization_id.present?
            event = find_organization!(organization_id)
            context.authorize!(event, :show_in_v4?)
            ledgers = [event.ledger]
            tags = event.tags
          else
            # Every organization the user is on, as in list_organizations
            events = context.user.events.not_hidden
            ledgers = Ledger.where(primary: true, event: events)
            tags = Tag.where(event: events)
          end

          conditions = [SetLedgerFilters::VISIBLE]
          conditions << QueryTranslator.new(tags:).translate(query) if query.present?

          items = Ledger::Query.new({ "$and": conditions })
                               .execute(ledgers:, preloads: [{ canonical_transactions: :category, canonical_pending_transactions: :category }])
                               .where.associated(:hcb_code)
          summary = TransactionSummary.new(items)

          page = items.offset(offset).limit(limit + 1).to_a
          has_more = page.size > limit

          {
            organization: (Serializer.organization(event) if event),
            transactions: serialize_transactions(page.first(limit)),
            has_more:,
            next_offset: (offset + limit if has_more),
            summary: summary.totals
          }.compact.merge(group_by ? summary.groups(group_by) : {})
        end

      end

    end
  end
end
