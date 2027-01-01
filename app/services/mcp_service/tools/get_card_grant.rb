# frozen_string_literal: true

module McpService
  module Tools
    class GetCardGrant < Base
      tool_name "get_card_grant"
      title "Get card grant"
      description <<~DESCRIPTION.squish
        Gets one card grant by its ID (cdg_...), from list_card_grants: what was granted and what's left
        (in cents), its status and state, purpose, recipient, card, spending limits and expiry.
        See list_card_grants for what the fields mean. An invited grant (state) has no card yet.
        list_transactions doesn't include or filter by a grant's purchases; if there's a get_card tool, give it card's id to see them.
      DESCRIPTION
      input_schema(
        properties: {
          card_grant_id: { type: "string", description: "The card grant's ID (cdg_...)." }
        },
        required: ["card_grant_id"]
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(context, card_grant_id:)
          grant = CardGrant.find_by_public_id!(card_grant_id)
          context.authorize!(grant, :view_grant_page?)

          serialize_card_grants(context, [grant]).sole
        end

      end

    end
  end
end
