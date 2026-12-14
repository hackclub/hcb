# frozen_string_literal: true

module Api
  module V5
    class TransactionsController < ApplicationController
      require_access :index, scope: "transactions:read", anonymous: true
      require_access :show, scope: "transactions:read", anonymous: true
      require_access :update, scope: "transactions:write"

      after_action :verify_authorized, only: :update

      def index
        organization_id = request.query_parameters["organization_id"]
        raise InvalidOperation, "organization_id is required" if organization_id.blank?

        organization = Event.find_by_public_id!(organization_id)
        ledger = organization.ledger
        raise ActiveRecord::RecordNotFound if ledger.nil?

        render json: reader(ledger).index(
          after: request.query_parameters["after"],
          limit: page_limit
        )
      end

      def show
        ledger = Ledger.joins(:mappings)
                       .where(ledger_mappings: { on_primary_ledger: true })
                       .where(ledger_mappings: { ledger_item_id: Ledger::Item.where_public_id(params[:id]).select(:id) })
                       .where.not(event_id: nil).take!

        render json: reader(ledger).show(params[:id])
      end

      def update
        body = memo_patch
        item = Ledger::Item.find_by_public_id!(params[:id])

        result = item.with_lock do
          mapping = item.ledger_mappings.lock.find_by!(on_primary_ledger: true)
          raise ActiveRecord::RecordNotFound unless mapping.ledger.event

          authorize item, :update_memo?
          item.update_custom_memo!(body["memo"]) if body.key?("memo")
          Representation.memo_update(item)
        end

        render json: result
      end

      private

      def reader(ledger)
        Transactions::Read.new(actor: pundit_user, ledger:) do
          expand = request.query_parameters["expand"]
          next unless expand
          raise InvalidOperation, "Unsupported expansion" unless expand == "organization"

          require_scope!("organizations:read") if current_user
          actor = policy_actor(resource: "organizations", operation: "read")
          raise Pundit::NotAuthorizedError unless EventPolicy.new(actor, ledger.event).view_transparency_resource?

          Representation.organization(ledger.event)
        end
      end

      def pundit_user
        policy_actor(resource: "transactions", operation: action_name == "update" ? "write" : "read")
      end

      def page_limit
        raw = request.query_parameters["limit"]
        return 25 if raw.nil?

        limit = Integer(raw, 10, exception: false) if raw.is_a?(String) && /\A[0-9]+\z/.match?(raw)
        raise InvalidOperation, "limit must be an integer from 1 to 100" unless limit&.between?(1, 100)

        limit
      end

      def memo_patch
        unless request.media_type == "application/json"
          raise InvalidOperation, "Content-Type must be application/json"
        end

        body = request.request_parameters
        raise InvalidOperation, "Only memo can be updated" unless (body.keys - ["memo"]).empty?
        raise InvalidOperation, "memo must be a string or null" unless body["memo"].nil? || body["memo"].is_a?(String)

        body
      end

    end
  end
end
