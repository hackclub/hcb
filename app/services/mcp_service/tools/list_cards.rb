# frozen_string_literal: true

module McpService
  module Tools
    class ListCards < Base
      DEFAULT_LIMIT = 25
      MAX_LIMIT = 100

      tool_name "list_cards"
      title "List cards"
      description <<~DESCRIPTION.squish
        Lists HCB cards, newest first: without organization_id, your own cards across all your organizations;
        with organization_id, every card on that organization (including card grant cards).
        status is active, inactive (not activated yet), frozen, canceled or deleted.
        last4 is left out until the cardholder activates the card.
        Card numbers, CVCs and expiry dates are never shown.
        Your own cards include ones from organizations you've left, which get_card refuses unless they're a card grant's.
        Use a card's id with get_card for how much it has spent, the balance behind it and its recent transactions.
        Page through results with `offset`.
      DESCRIPTION
      input_schema(
        properties: {
          organization_id: { type: "string", description: "The organization's ID (org_...) or slug, from list_organizations. Leave out to list your own cards." },
          limit: { type: "integer", minimum: 1, maximum: MAX_LIMIT, description: "How many to return (default #{DEFAULT_LIMIT})." },
          offset: { type: "integer", minimum: 0, description: "How many to skip, for paging (default 0)." }
        }
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        # As the v4 API lists cards: an organization's with EventPolicy#card_overview_in_v4?,
        # and your own (GET /user/cards) with no check.
        def perform(context, organization_id: nil, limit: DEFAULT_LIMIT, offset: 0)
          if organization_id.present?
            event = find_organization!(organization_id)
            context.authorize!(event, :card_overview_in_v4?)
            cards = event.stripe_cards
          else
            cards = context.user.stripe_cards
          end

          page = cards.includes(:event, :user, card_grant: [:event, :user])
                      .order(created_at: :desc, id: :desc)
                      .offset(offset).limit(limit + 1).to_a
          has_more = page.size > limit

          {
            organization: (Serializer.organization(event) if event),
            cards: page.first(limit).map { |card| serialize_card(context, card) },
            has_more:,
            next_offset: (offset + limit if has_more)
          }.compact
        end

      end

    end
  end
end
