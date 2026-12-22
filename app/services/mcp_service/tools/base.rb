# frozen_string_literal: true

module McpService
  module Tools
    # Every HCB tool goes through here: it runs the tool and turns the errors a tool is expected to hit (not found, not
    # allowed, invalid input) into an MCP tool error the model can read and
    # act on, instead of a JSON-RPC internal error.
    class Base < MCP::Tool
      class << self
        def call(server_context:, **arguments)
          result = perform(server_context[:hcb], **arguments)
          MCP::Tool::Response.new([{ type: "text", text: result.to_json }], structured_content: result)
        rescue ActiveRecord::RecordNotFound
          error_response("Not found. Check the ID and that you have access to it.")
        rescue Authz::NotAuthorized
          error_response("You don't have permission to do that.")
        rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotSaved => e
          error_response(e.record&.errors&.full_messages&.to_sentence.presence || e.message)
        rescue InvalidArgument, Ledger::Query::Error => e
          error_response(e.message)
        end

        private

        def perform(context, **arguments)
          raise NotImplementedError
        end

        def error_response(message)
          MCP::Tool::Response.new([{ type: "text", text: message }], error: true)
        end

        def find_organization!(id)
          Event.find_by_public_id(id) || Event.find_by!(slug: id)
        end

        # A transaction is a ledger item, and its ID is the ledger item's (lit_...).
        # HcbCode IDs (txn_...) are deprecated but still accepted, for clients
        # that stored them. Only items with an HCB code are transactions here,
        # as on a ledger (see Serializer.transaction).
        def find_transaction!(id)
          item = Ledger::Item.find_by_public_id(id) || HcbCode.find_by_public_id(id)&.ledger_item
          raise ActiveRecord::RecordNotFound if item&.hcb_code.nil?

          item
        end

        def serialize_transactions(items)
          Serializer.transactions(items)
        end

        # A card's last 4 digits are shown as the v4 API shows them: once it's
        # been activated, to whoever can see the card (StripeCardPolicy#show?).
        def serialize_card_grants(context, grants)
          ActiveRecord::Associations::Preloader.new(records: grants, associations: [:card_grant_setting, :ledger, :user, :event, :pre_authorization, :reimbursement_report, { stripe_card: [:event, :user, :card_grant] }]).call
          balances = Serializer.card_grant_balances(grants)

          grants.map do |grant|
            card = grant.stripe_card
            card_last4 = card.last4 if card&.initially_activated? && context.allowed_to?(card, :show?)

            show_slug = grant.user == context.user || context.allowed_to?(grant, :view_email?)

            Serializer.card_grant(grant, balance_cents: balances.fetch(grant), show_slug:, card_last4:)
          end
        end

      end

    end
  end
end
