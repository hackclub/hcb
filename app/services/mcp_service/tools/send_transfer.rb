# frozen_string_literal: true

module McpService
  module Tools
    class SendTransfer < Base
      MEMO_LIMIT = 60 # the transfer form's limit

      tool_name "send_transfer"
      title "Send transfer"
      description <<~DESCRIPTION.squish
        Sends money from one of your HCB organizations to another HCB organization (an HCB transfer).
        You must be a manager of the sending organization, and the receiving organization must be one you're in
        or a transparent (public) one. This moves real money: confirm the amount, memo, and both organizations
        with the user before calling. HCB reviews each transfer before the money moves, so the transfer starts
        out pending.
      DESCRIPTION
      input_schema(
        properties: {
          from_organization_id: { type: "string", description: "The sending organization (org_... or its slug)." },
          to_organization_id: { type: "string", description: "The receiving organization (org_... or its slug)." },
          amount_cents: { type: "integer", minimum: 1, description: "The amount to send, in cents (2500 sends $25.00)." },
          memo: { type: "string", minLength: 1, maxLength: MEMO_LIMIT, description: "What the transfer is for. Shown as the memo on both organizations' ledgers." }
        },
        required: ["from_organization_id", "to_organization_id", "amount_cents", "memo"]
      )
      # Nothing is deleted, but money moves, so clients should confirm it like a destructive call.
      annotations(read_only_hint: false, destructive_hint: true, idempotent_hint: false, open_world_hint: false)

      class << self
        private

        # The MCP SDK checks the arguments against the schema (the amount is positive, the memo fits) before calling.
        def perform(context, from_organization_id:, to_organization_id:, amount_cents:, memo:)
          source_event = find_organization!(from_organization_id)
          destination_event = find_organization!(to_organization_id)
          context.authorize!(Disbursement.new(source_event:, destination_event:), :create?)

          disbursement = DisbursementService::Create.new(
            source_event_id: source_event.id,
            destination_event_id: destination_event.id,
            name: memo,
            amount: Money.from_cents(amount_cents),
            requested_by_id: context.user.id,
            fronted: Disbursement.frontable?(source_event:, destination_event:, requested_by: context.user),
            # Admins act as regular users over MCP (see Context#pundit_user), so
            # their transfers are reviewed and balance-checked like anyone else's.
            skip_auto_approve: true,
            # Only plain transfers for now, like the v4 API: a payment needs a
            # category and a repayment needs the transactions it repays.
            transfer_type: "transfer",
            category_assignment_strategy: "automatic"
          ).run

          { transfer: Serializer.transfer(disbursement) }
        rescue DisbursementService::Create::UserError => e
          raise InvalidArgument, e.message
        end

      end

    end
  end
end
