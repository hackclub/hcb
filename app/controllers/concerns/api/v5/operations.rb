# frozen_string_literal: true

module Api
  module V5
    # Declares what each action of a controller is. Everything enforced before
    # the action runs is read from here:
    #
    #   operation :update, "tags.update", scope: "tags:write", confirmation: :none, rule: :update?
    #
    # scope:         the scope a token needs, or :none
    # also_requires: "payment_details:read", when the whole response is bank details
    # anonymous:     whether it works without a token (GET only)
    # first_party:   only HCB's own apps may call it
    # secret:        returns a short-lived secret, so it's never stored or logged
    # confirmation:  whether an AI app needs its user's approval. Every write says
    # idempotency:   :required for a new payment, :optional for other POSTs
    # idempotency_resource: the model that keeps the key of a payment for good
    # mcp:           false keeps it from AI apps; say why in mcp_reason:
    # rate:          which rate limit it counts towards
    # paginated:, sortable:, expand: what the list or object supports
    # rule:          the policy rule, asked by `load!` and for `permissions`
    # state:         a predicate on the record. 422 invalid_state when false
    # noop_if:       a predicate on the record. When true, nothing runs: 200
    # permission:    its key in `permissions`, or false
    # payment_amount: a method giving the USD cents to check against the token's
    #                payment limit, or :none
    # feature:       a Flipper flag. 404 when it's off for the organization
    # organization:  :required, :path (the ID in the path is an organization's) or :none
    module Operations
      extend ActiveSupport::Concern

      included do
        class_attribute :operations, instance_writer: false, default: {}.freeze
      end

      class_methods do
        def operation(action, id, scope:, **)
          declared = Api::V5::Operation.new(self, action, id, scope:, **)
          self.operations = operations.merge(declared.action => declared).freeze
        end
      end

      private

      def current_operation
        @current_operation ||= Api::V5::OperationRegistry.for(controller_path, action_name)
      end

    end
  end
end
