# frozen_string_literal: true

module McpService
  module Tools
    class ListFilterValues < Base
      # The ledger's merchant filter shows 30, enough for a menu a person
      # scrolls. A model can only pick from what it's given, so it gets more,
      # but not all of them: some organizations have charged at thousands.
      MERCHANT_LIMIT = 100

      tool_name "list_filter_values"
      title "List filter values"
      description <<~DESCRIPTION.squish
        Lists the values list_transactions' `query` filters take for one organization.
        author takes a user's `slug`: users are its members and anyone who authored one of its transactions, and `you` is you.
        tag takes a tag's `id`, category a category's `slug`, and merchant a merchant's `id`.
        Merchants are the ones its cards have been charged at, most charged first. Only the first #{MERCHANT_LIMIT} are listed,
        so when has_more_merchants is true, search memos for the others.
      DESCRIPTION
      input_schema(
        properties: {
          organization_id: { type: "string", description: "The organization's ID (org_...) or slug, from list_organizations." }
        },
        required: ["organization_id"]
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(context, organization_id:)
          event = find_organization!(organization_id)
          context.authorize!(event, :show_in_v4?)

          merchants = event.merchants(limit: MERCHANT_LIMIT + 1)

          {
            organization: Serializer.organization(event),
            you: Serializer.user(context.user),
            users: event.ledger_users.map { |user| Serializer.user(user) },
            tags: event.tags.map { |tag| Serializer.tag(tag) },
            categories: TransactionCategory::Definition.filterable(event).values.map { |definition| Serializer.category(definition) },
            merchants: merchants.first(MERCHANT_LIMIT).map { |merchant| Serializer.merchant(merchant[:id], merchant[:name]) },
            has_more_merchants: merchants.size > MERCHANT_LIMIT
          }
        end

      end

    end
  end
end
