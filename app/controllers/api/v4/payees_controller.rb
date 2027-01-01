# frozen_string_literal: true

module Api
  module V4
    class PayeesController < ApplicationController
      include SetEvent

      before_action :set_api_event, only: [:index, :create]

      def index
        authorize! @event, with: PayeePolicy

        payees = @event.payees.not_archived
        # An exact match, for warning about a duplicate before adding a payee.
        payees = payees.where(email: params[:email].to_s) if params[:email].present?
        payees = payees.where(id: @event.payees.search(params[:q].to_s).reorder(nil).select(:id)) if params[:q].present?

        @payees = paginate_relation(payees.includes(:event, legal_entity: { default_payout_method: :details }))
      end

      require_oauth2_scope "payees:read", :index

      def show
        @payee = authorize! Payee.find_by_public_id!(params[:id])
      end

      require_oauth2_scope "payees:read", :show

      def create
        @payee = @event.payees.build(payee_attributes)
        authorize! @payee

        PayeeService::Create.new(
          payee: @payee,
          managed: ActiveModel::Type::Boolean.new.cast(params.dig(:payee, :managed)),
          entity_type: params.dig(:payee, :entity_type)
        ).run!

        render :show, status: :created
      end

      require_oauth2_scope "payees:write", :create

      def update
        @payee = authorize! Payee.not_archived.find_by_public_id!(params[:id])

        # Locked so the email can't change while the recipient is linking.
        @payee.with_lock { @payee.update!(payee_attributes) }

        render :show
      end

      require_oauth2_scope "payees:write", :update

      def archive
        @payee = authorize! Payee.not_archived.find_by_public_id!(params[:id])
        @payee.archive!

        render :show
      end

      require_oauth2_scope "payees:write", :archive

      private

      def payee_attributes
        params.require(:payee).permit(:name, :email).transform_keys { |key| key == "name" ? "display_name" : key }
      end

    end
  end
end
