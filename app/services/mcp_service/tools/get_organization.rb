# frozen_string_literal: true

module McpService
  module Tools
    class GetOrganization < Base
      tool_name "get_organization"
      title "Get organization"
      description <<~DESCRIPTION.squish
        Gets one organization's details: its balances, plan and fee rate, parent organization,
        sub-organizations (when you can see them), member count and when it was created.
        Amounts are in cents. balance_cents is what the organization can spend now, as in list_organizations:
        its ledger balance (ledger_balance_cents) less the fees it owes HCB (fees_owed_cents).
        pending_incoming_cents and pending_outgoing_cents add up the transactions that haven't settled yet
        (outgoing is negative).
        fee_percentage is the share of incoming money HCB keeps as its fee, e.g. 7.0 for 7%.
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

          role = event.organizer_positions.find_by(user: context.user)&.role

          Serializer.organization(event, role:, include_balance: true).merge(
            ledger_balance_cents: event.ledger.balance_cents,
            fees_owed_cents: [event.ledger.fronted_fee_balance_cents, 0].max,
            pending_incoming_cents: event.pending_incoming_balance_v2_cents,
            pending_outgoing_cents: event.pending_outgoing_balance_v2_cents,
            plan: event.plan&.label,
            fee_percentage: (event.revenue_fee * 100).to_f,
            transparent: event.is_public?,
            financially_frozen: event.financially_frozen?,
            playground_mode: event.demo_mode?,
            member_count: event.organizer_positions.count,
            created_at: event.created_at.iso8601,
            sub_organizations: (sub_organizations(event) if context.allowed_to?(event, :sub_organizations_in_v4?))
          ).compact
        end

        # As the v4 API's sub_organizations lists them, minus hidden ones,
        # which list_organizations leaves out too.
        def sub_organizations(event)
          event.subevents.not_hidden.order(:name).map { |subevent| Serializer.organization(subevent) }
        end

      end

    end
  end
end
