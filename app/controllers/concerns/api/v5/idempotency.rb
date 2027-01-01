# frozen_string_literal: true

module Api
  module V5
    # Lets a client send a write again without doing it twice. The first request's
    # response is kept under the key it was sent with. A payment also keeps the key
    # itself, so a retry finds it after the stored response is gone.
    module Idempotency
      extend ActiveSupport::Concern

      private

      attr_reader :idempotency_key

      def request_fingerprint
        @request_fingerprint ||= Api::V5::RequestDigest.call(
          operation_id: current_operation.id, path_params: request.path_parameters.slice(:id),
          query: query_params, body: @multipart_digest || body_params
        )
      end

      # Runs once the caller is known to be allowed to make this request now.
      def idempotency_replay!
        return if performed? || idempotency_key.nil?

        @stored_request = ApiIdempotencyKey.find_by(api_authorization: current_authorization, key: idempotency_key)
        return replay_stored if @stored_request&.completed? && @stored_request.expires_at.future?
        raise in_progress if @stored_request&.running?

        replay_payment if current_operation.idempotency == :required
      end

      def replay_stored
        raise key_reused if @stored_request.request_fingerprint != request_fingerprint

        @idempotency_outcome = :replayed
        response.headers["Idempotent-Replayed"] = "true"
        self.status = @stored_request.response_status
        self.content_type = "application/json"
        self.response_body = @stored_request.response_body
      end

      def replay_payment
        found = current_operation.idempotency_resource.find_by_idempotency(current_authorization, idempotency_key)
        return if found.nil?

        hook = :"replay_resource_#{action_name}"
        record = respond_to?(hook, true) ? send(hook, found) : found
        instance_variable_set(:"@#{current_operation.object}", record)

        @idempotency_outcome = :resource_replayed
        response.headers["Idempotent-Replayed"] = "true"
        render :show, status: :ok
      end

      # What a payment stores of the key it's created with.
      def idempotency_attributes
        raise "#{current_operation.id} was reached without an idempotency key" if idempotency_key.nil?

        { idempotency_key:, api_authorization_id: current_authorization.id }
      end

      def record_idempotent_result
        raise "#{current_operation.id} was reached without an idempotency key" if current_operation.idempotency == :required && idempotency_key.nil?
        return yield if idempotency_key.nil?

        stored = reserve_key
        succeeded = false
        begin
          yield
          succeeded = response.successful?
          store_response(stored) if succeeded
        ensure
          # Nothing is kept of a request that failed, so it can be sent again
          stored.destroy! unless succeeded
        end
      end

      def reserve_key
        attributes = { operation_id: current_operation.id, request_fingerprint:, state: :in_progress, locked_at: Time.current, expires_at: 1.day.from_now }

        if @stored_request
          # Whoever held it stopped halfway, or it expired. Only one request takes over
          taken = ApiIdempotencyKey.where(id: @stored_request.id, updated_at: @stored_request.updated_at)
                                   .update_all(**attributes, response_body_ciphertext: nil, response_status: nil, updated_at: Time.current)
          raise in_progress if taken.zero?

          return @stored_request.reload
        end

        ApiIdempotencyKey.transaction(requires_new: true) do
          ApiIdempotencyKey.create!(api_authorization: current_authorization, key: idempotency_key, **attributes)
        end
      rescue ActiveRecord::RecordNotUnique
        raise in_progress
      end

      def store_response(stored)
        @idempotency_outcome = :stored
        record = instance_variable_get(:"@#{current_operation.object}")
        record = nil unless record.is_a?(ApplicationRecord)

        stored.update!(
          state: :completed, response_status: response.status, response_body: response.body, resource_type: record&.class&.polymorphic_name,
          resource_id: record&.id, expires_at: ApiIdempotencyKey::RETENTION.fetch(current_operation.idempotency).from_now
        )
      end

      def in_progress
        Api::V5::Error.new(409, "idempotency_in_progress", "A request with this Idempotency-Key is still running. Try again shortly.")
      end

      def key_reused
        record = @stored_request.resource_type&.safe_constantize&.find_by(id: @stored_request.resource_id)
        resource_id = record.public_id if record.respond_to?(:public_id)

        Api::V5::Error.new(400, "idempotency_key_reused", "This Idempotency-Key was used for a different request.", **{ resource_id: }.compact)
      end

    end
  end
end
