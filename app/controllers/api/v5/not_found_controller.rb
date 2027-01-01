# frozen_string_literal: true

module Api
  module V5
    # Answers every unknown path under /api/v5, without checking credentials.
    class NotFoundController < ApplicationController
      skip_before_action :assign_request_context, :authenticate!, :rate_limit!, :enforce_scope!,
                         :parse_and_validate_request!, :set_paper_trail_whodunnit, :prepare_operation!,
                         :idempotency_replay!, :validate_operation!, :enforce_payment_limit!, :require_confirmation!
      skip_around_action :record_idempotent_result
      skip_after_action :verify_authorized, :verify_list_scoped, :set_response_headers

      def show
        raise Api::V5::Error.not_found
      end

    end
  end
end
