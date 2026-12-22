# frozen_string_literal: true

module McpService
  module Tools
    class ListCardGrants < Base
      DEFAULT_LIMIT = 25
      MAX_LIMIT = 100

      tool_name "list_card_grants"
      title "List card grants"
      description <<~DESCRIPTION.squish
        Lists card grants, newest first: without organization_id, the grants you've been given;
        with organization_id, the grants that organization has sent (if you can see its transfers).
        A card grant is money an organization gives someone to spend on an HCB card. If any of
        allowed_merchants, allowed_categories (merchant categories) or keyword_lock (a regular expression for
        the merchant's name) are set, a purchase has to match at least one of them. A grant can also block
        merchants and categories, which aren't shown, so don't promise that a purchase will go through. Amounts are in cents: amount_cents is what was granted
        (plus top-ups, minus withdrawals), balance_cents what's left to spend.
        status is active, canceled (returned to the organization) or expired. state is the more specific
        status HCB's website shows: invited (active, but the recipient hasn't activated it, so there's no
        card yet), active, frozen (its card is frozen or inactive), fraudulent (its pre-authorization was
        flagged as suspected fraud), converted_to_reimbursement (canceled, and turned into a reimbursement
        report), returned (canceled otherwise) or expired.
        card is the grant's card, left out until the recipient activates the grant.
        list_transactions doesn't include or filter by a grant's purchases; if there's a get_card tool, give it card's id to see them.
        Page through results with `offset`. Get one grant with get_card_grant.
      DESCRIPTION
      input_schema(
        properties: {
          organization_id: { type: "string", description: "The organization's ID (org_...) or slug, from list_organizations. Leave out for the grants you've been given." },
          limit: { type: "integer", minimum: 1, maximum: MAX_LIMIT, description: "How many to return (default #{DEFAULT_LIMIT})." },
          offset: { type: "integer", minimum: 0, description: "How many to skip, for paging (default 0)." }
        }
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        # As Api::V4::CardGrantsController#index lists them.
        def perform(context, organization_id: nil, limit: DEFAULT_LIMIT, offset: 0)
          if organization_id.present?
            event = find_organization!(organization_id)
            context.authorize!(event, :transfers_in_v4?)
            grants = event.card_grants
          else
            grants = context.user.card_grants
          end

          page = grants.order(created_at: :desc, id: :desc).offset(offset).limit(limit + 1).to_a
          has_more = page.size > limit

          {
            organization: (Serializer.organization(event) if event),
            card_grants: serialize_card_grants(context, page.first(limit)),
            has_more:,
            next_offset: (offset + limit if has_more)
          }.compact
        end

      end

    end
  end
end
