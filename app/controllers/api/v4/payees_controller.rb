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

        @payees = paginate_relation(payees.includes(:event, legal_entity: { default_payout_method: :details }), cursor_scope: @event.payees)
      end

      require_oauth2_scope "payees:read", :index

      def show
        @payee = authorize! Payee.find_by_public_id!(params[:id])
      end

      require_oauth2_scope "payees:read", :show

      def create
        @payee = @event.payees.build(payee_attributes)
        authorize! @payee

        managed = ActiveModel::Type::Boolean.new.cast(payee_params[:managed])
        entity_type = payee_params[:entity_type]
        if managed && !LegalEntity.entity_types.key?(entity_type)
          raise ArgumentError, "A managed payee needs an entity_type, one of: #{LegalEntity.entity_types.keys.join(", ")}."
        end

        PayeeService::Create.new(payee: @payee, managed:, entity_type:).run!

        render :show, status: :created
      end

      require_oauth2_scope "payees:write", :create

      def update
        set_active_payee

        # Locked so the email can't change while the recipient is linking.
        @payee.with_lock do
          @payee.assign_attributes(payee_attributes)
          enforce_sudo_threshold_on_email_change!
          @payee.save!
        end

        render :show
      end

      require_oauth2_scope "payees:write", :update

      def archive
        set_active_payee
        @payee.archive!

        render :show
      end

      require_oauth2_scope "payees:write", :archive

      private

      # Authorized before archived_at is looked at, so that only the payee's
      # own team can tell an archived payee from an active one.
      def set_active_payee
        @payee = authorize! Payee.find_by_public_id!(params[:id])
        raise ActiveRecord::RecordNotFound.new(nil, Payee.name) if @payee.archived?
      end

      # Waiting payments follow the email to whoever onboards with it, and the
      # API can't ask for sudo mode, so a payment above its threshold pins the email.
      def enforce_sudo_threshold_on_email_change!
        return unless @payee.email_changed?
        return if @payee.payments.awaiting_transfer.maximum(:amount_cents).to_i <= SudoModeHandler::THRESHOLD_CENTS

        threshold = ApplicationController.helpers.render_money(SudoModeHandler::THRESHOLD_CENTS)
        raise ArgumentError, "This recipient's email can't be changed via API while a payment to them above the sudo mode threshold of #{threshold} is waiting to be sent."
      end

      def payee_params
        params.expect(payee: [:name, :email, :managed, :entity_type])
      end

      def payee_attributes
        payee_params.slice(:name, :email).transform_keys { |key| key == "name" ? "display_name" : key }
      end

    end
  end
end
