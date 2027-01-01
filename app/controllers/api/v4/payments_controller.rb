# frozen_string_literal: true

module Api
  module V4
    class PaymentsController < ApplicationController
      include SetEvent

      before_action :set_api_event, only: [:index, :create]
      before_action :set_payment, only: [:show, :cancel, :retry]

      helper_method :recipient_payout_details?

      def index
        authorize! @event, to: :payments_in_v4?

        payments = @event.payments
        payments = payments.where(payee: @event.payees.find_by_public_id!(params[:payee_id])) if params[:payee_id].present?
        payments = payments.where(aasm_state: status_filter) if params[:status].present?

        @payments = paginate_relation(
          payments.includes(
            :event,
            :creator,
            :payee,
            legal_entity: { default_payout_method: :details },
            attempts: [{ payout_method: :details }, { payout: { ledger_item: :hcb_code } }],
            current_attempt: :payout
          ),
          cursor_scope: @event.payments
        )
      end

      require_oauth2_scope "payments:read", :index

      def show
        authorize! @payment, to: :show_in_v4?
      end

      require_oauth2_scope "payments:read", :show

      def create
        authorize! @event, with: PaymentPolicy

        payee = @event.payees.not_archived.find_by_public_id!(payment_params[:payee_id])
        # An integer column would cut "12.50" down to 12 without a word.
        amount = payment_params[:amount_cents]
        raise ArgumentError, "The amount must be a whole number of cents." if amount.present? && !amount.to_s.match?(/\A-?\d+\z/)

        @payment = Payment.new(payment_params.slice(:amount_cents, :purpose, :classification).compact_blank.merge(payee:, creator: current_user, currency: "USD"))
        enforce_sudo_threshold!(@payment.amount_cents)

        PaymentService::Create.new(
          payment: @payment,
          files:,
          upload_method: :api,
          **payout_method_options(payee)
        ).run!

        # Saving may have started the transfer, which moves the payment along.
        @payment.reload

        render :show, status: :created
      rescue ActiveRecord::RecordInvalid => e
        raise unless e.record.is_a?(LegalEntity::PayoutMethod)

        # Its own messages name the field, like "Routing number must be 9 digits".
        render json: { error: "invalid_record", messages: e.record.error_messages }, status: :bad_request
      end

      require_oauth2_scope "payments:write", :create

      def cancel
        authorize! @payment

        @payment.with_lock do
          # mark_canceled! answers false, rather than raising, when it can't save.
          canceled = @payment.may_mark_canceled? && @payment.mark_canceled!(current_user)
          raise ArgumentError, "This payment can't be canceled." unless canceled
        end
        @payment.reload

        render :show
      end

      require_oauth2_scope "payments:write", :cancel

      def retry
        authorize! @payment
        raise ArgumentError, "This payment can't be retried." unless @payment.retryable?

        enforce_sudo_threshold!(@payment.amount_cents)

        @payment.retry!
        @payment.reload

        render :show
      end

      require_oauth2_scope "payments:write", :retry

      private

      def set_payment
        @payment = Payment.find_by_public_id!(params[:id])
      end

      def payment_params
        params.expect(payment: [:payee_id, :amount_cents, :purpose, :classification])
      end

      # Only real uploads: Active Storage would read a string as the signed ID
      # of a file that's already stored.
      def files
        Array.wrap(params.dig(:payment, :file)).select { |file| file.respond_to?(:tempfile) }
      end

      # The payout details to save on a managed payee, if any were sent.
      def payout_method_options(payee)
        details = params.dig(:payment, :payout_method)
        return {} if details.blank?
        raise ArgumentError, "This recipient enters their own payout details." unless payee.managed?

        type = details[:type] if details.is_a?(ActionController::Parameters)
        details_class = LegalEntity::PayoutMethod.details_class_for_kind(type)
        raise ArgumentError, "The payout method's type must be one of: #{LegalEntity::PayoutMethod.kinds.join(", ")}." if details_class.nil?

        # Every payment to the legal entity that's waiting on a transfer goes
        # out to the new details too. One with a transfer on its way keeps
        # the details that transfer was made with.
        enforce_sudo_threshold!(
          payee.legal_entity.payments.awaiting_transfer.maximum(:amount_cents),
          "This recipient's payout details can't be changed via API while a payment to them above the sudo mode threshold of %s is waiting to be sent."
        )

        attributes = details.permit(*details_class.permitted_attributes)
        # The web form sends saved details back masked, and the service takes
        # a masked value to mean "keep what's saved".
        if attributes.values.any? { |value| value.to_s.include?("•") }
          raise ArgumentError, "Payout details can't hold masked values (•). Leave payout_method out to keep the details already saved."
        end

        { payout_method_type: details_class.name, payout_method_attrs: attributes }
      end

      # The API can't ask for sudo mode, so payments stop at its threshold, the
      # same as raw transfers.
      def enforce_sudo_threshold!(amount_cents, message = "Payments above the sudo mode threshold of %s are not allowed via API.")
        return if amount_cents.to_i <= SudoModeHandler::THRESHOLD_CENTS

        raise ArgumentError, format(message, ApplicationController.helpers.render_money(SudoModeHandler::THRESHOLD_CENTS))
      end

      # Asked once a request: every payment it renders is the same organization's.
      def recipient_payout_details?(event)
        return @recipient_payout_details if defined?(@recipient_payout_details)

        @recipient_payout_details = allowed_to?(:recipient_payout_details?, event, with: EventPolicy)
      end

      def status_filter
        states = Payment.aasm.states.map { |state| state.name.to_s }
        statuses = params[:status].to_s.split(",").map(&:strip)
        unknown = statuses - states
        raise ArgumentError, "Unknown status: #{unknown.join(", ")}. Statuses are: #{states.join(", ")}." if unknown.any?

        statuses
      end

    end
  end
end
