# frozen_string_literal: true

module Api
  module V5
    # Makes an AI app get its user's approval before it does something that
    # matters. By now the request is known to be allowed and valid, so nobody is
    # asked to approve something that can't happen.
    module Confirmation
      extend ActiveSupport::Concern

      private

      def require_confirmation!
        return if performed? || !current_operation.confirmed? || !api_access.requires_confirmation?

        id = request.env["hcb.api.confirmation_id"]
        id.present? ? claim_confirmation(id) : ask_for_confirmation
      end

      def ask_for_confirmation
        confirmations = ApiConfirmation.where(api_authorization: current_authorization)
        # One that ran out stops counting as pending even before the job gets to it
        confirmations.pending.where(expires_at: ..Time.current).update_all(status: :expired)

        confirmation = confirmations.pending.find_by(request_digest: request_fingerprint)
        confirmation ||= create_confirmation(confirmations)

        raise confirmation_error("required", "Ask the user to approve this at the URL, then send it again with the confirmation's ID.", confirmation)
      end

      def create_confirmation(confirmations)
        if confirmations.pending.count >= ApiConfirmation::MAX_PENDING
          raise Api::V5::Error.rate_limited(retry_after: seconds_until(confirmations.pending.minimum(:expires_at)))
        end

        recent = confirmations.where(created_at: 1.hour.ago..)
        if recent.count >= ApiConfirmation::MAX_PER_HOUR
          raise Api::V5::Error.rate_limited(retry_after: seconds_until(recent.minimum(:created_at) + 1.hour))
        end

        confirmations.create!(
          user: current_user, operation_id: current_operation.id, request_digest: request_fingerprint, event: acting_organization, status: :pending,
          summary: send(:"confirmation_summary_#{action_name}").truncate(200),
          request: { path: request.path_parameters.slice(:id), query: query_params, body: body_params, context: confirmation_context }.to_json
        )
      rescue ActiveRecord::RecordNotUnique
        confirmations.pending.find_by!(request_digest: request_fingerprint)
      end

      # What the page shows beside the request, like the list it would replace.
      def confirmation_context
        hook = :"confirmation_context_#{action_name}"

        respond_to?(hook, true) ? send(hook) : {}
      end

      def claim_confirmation(id)
        confirmation = ApiConfirmation.where(api_authorization: current_authorization).find_by_public_id(id)
        raise confirmation_error("mismatch", "That confirmation is for another request.") if confirmation&.request_digest != request_fingerprint

        case confirmation.status
        when "denied" then raise confirmation_error("denied", "The user said no. Don't ask again unless they tell you to.")
        when "consumed", "executing" then raise confirmation_error("used", "That confirmation has already been used.")
        end
        raise confirmation_error("expired", "That confirmation ran out. Send the request without it to ask again.") if confirmation.expired? || confirmation.past_expiry?
        raise confirmation_error("pending", "The user hasn't answered yet.", confirmation) if confirmation.pending?
        raise confirmation_error("used", "That confirmation has already been used.") unless confirmation.claim!

        @confirmation = confirmation
        count_confirmation("executed")
      end

      # Uses the approval up if the request worked, and gives it back if not.
      def record_idempotent_result(&)
        return super if @confirmation.nil?

        succeeded = false
        begin
          super
          succeeded = response.successful?
        ensure
          @confirmation.finish!(succeeded)
        end
      end

      def confirmation_error(kind, message, confirmation = nil)
        count_confirmation(kind)
        details = { id: confirmation.public_id, url: api_confirmation_url(confirmation.public_id), summary: confirmation.summary, expires_at: confirmation.expires_at.utc.iso8601(3) } if confirmation

        Api::V5::Error.new(403, "confirmation_#{kind}", message, **{ confirmation: details }.compact)
      end

      def count_confirmation(outcome)
        @confirmation_outcome = outcome
        Appsignal.increment_counter("v5_confirmations", 1, outcome:)
      end

      def seconds_until(time) = [(time - Time.current).ceil, 1].max

    end
  end
end
