# frozen_string_literal: true

module Api
  module V5
    # One operation of the API, as its controller declares it with `operation`
    # (see Api::V5::Operations), joined with its route and its documentation in
    # openapi/v5/resources.
    class Operation
      RATES = %i[read list write money upload export].freeze
      OPTIONS = %i[
        also_requires anonymous first_party secret confirmation idempotency idempotency_resource mcp mcp_reason rate
        paginated sortable expand rule state noop_if permission payment_amount feature feature_actor organization
        public_collection admin
      ].freeze

      attr_reader :action, :id, :controller, :scope, :also_requires, :confirmation, :idempotency, :mcp_reason, :rate,
                  :expand, :rule, :state, :noop_if, :permission, :payment_amount, :feature, :feature_actor,
                  :organization, :admin
      # Filled in from the routes when OperationRegistry is built
      attr_accessor :method, :path_template

      def initialize(controller, action, id, scope:, **options)
        @controller = controller
        @action = action.to_sym
        @id = id
        @scope = scope
        @options = options

        unknown = options.keys - OPTIONS
        refuse("unknown options: #{unknown.join(", ")}") if unknown.any?
        refuse("the ID must be <resource>.<action>") unless id.match?(/\A[a-z_]+\.[a-z_]+\z/)

        assign_options
      end

      def resource = id.split(".").first
      def public_action = id.split(".").last
      def object = Openapi::Loader.object_for(resource)

      def anonymous? = @anonymous
      def first_party? = @first_party
      def secret? = @secret
      def mcp? = @mcp
      def paginated? = @paginated
      def sortable? = @sortable
      def public_collection? = @public_collection
      def confirmed? = confirmation == :required

      def get? = method == "GET"
      # Acts on one record, named in the path or by being the caller's own
      def member? = path_template.include?("{id}") || Openapi::Loader.singleton?(resource)

      # Every scope a token needs, and everything a missing one could be
      def scopes = [scope, also_requires].compact

      def idempotency_resource = @idempotency_resource&.constantize

      # From the documentation
      def documentation = Openapi::Loader.operation(id) || {}
      def summary = documentation["summary"]
      def description = documentation["description"]
      def keywords = documentation["keywords"] || []

      # Checks that need the HTTP method, which only the routes know.
      def validate_with_method!
        if get?
          refuse("a GET can't ask for confirmation") if @options.key?(:confirmation)
          refuse("a GET can't be idempotent: it always is") if idempotency != :none
        else
          refuse("declare confirmation: :required or :none") unless confirmation.in?(%i[required none])
          refuse("only a GET can be anonymous") if anonymous?
          refuse("only a GET can be paginated") if paginated?
          refuse("declare rule:") if rule.nil? && member?
        end
        refuse("only a POST can have an idempotency key") if idempotency != :none && method != "POST"
        refuse("only a POST can return a secret") if secret? && method != "POST"
      end

      private

      def assign_options
        @anonymous = flag(:anonymous)
        @secret = flag(:secret)
        @first_party = flag(:first_party) || @secret
        @paginated = flag(:paginated)
        @sortable = flag(:sortable)
        @public_collection = flag(:public_collection)
        @expand = (@options[:expand] || {}).transform_keys(&:to_s).freeze
        @feature = @options[:feature]
        @feature_actor = @options.fetch(:feature_actor, :organization)
        @organization = one_of(:organization, %i[required path none], :required)
        @also_requires = @options[:also_requires]
        @admin = @options[:admin] && one_of(:admin, %i[read write])
        @state = predicate(:state)
        @noop_if = predicate(:noop_if)
        @rule = symbol(:rule)
        @payment_amount = symbol(:payment_amount)
        @idempotency_resource = @options[:idempotency_resource]&.to_s
        @confirmation = @options[:confirmation]

        assign_mcp
        check_scopes
        check_secret if @secret
      end

      # The defaults that depend on the HTTP method are set by `apply_method!`
      def assign_mcp
        @mcp = !@first_party && @options.fetch(:mcp, true)
        @mcp_reason = @options[:mcp_reason] || ("Only HCB's own apps can use this." if @first_party)
        refuse("say why with mcp_reason:") if !@mcp && @mcp_reason.blank?
      end

      def check_scopes
        refuse("also_requires: can only be payment_details:read") unless also_requires.in?([nil, "payment_details:read"])
        return if scope == :none && resource.in?(%w[token openapi])

        refuse("scope: must name a registered scope, not #{scope.inspect}") unless Openapi::Loader.scopes.include?(scope)
        expand.each_value { |name| refuse("expand: #{name} isn't a registered scope") unless Openapi::Loader.scopes.include?(name) }
      end

      def check_secret
        refuse("a secret can't be confirmed or idempotent") if @options.values_at(:confirmation, :idempotency).compact.any? { |value| value != :none }
        refuse("a secret is rate: :write") unless @options.fetch(:rate, :write) == :write
        @confirmation = :none
      end

      def flag(name) = @options.fetch(name, false).tap { |value| refuse("#{name}: must be true or false") unless value.in?([true, false]) }

      def symbol(name)
        value = @options[name]
        refuse("#{name}: must be a symbol") unless value.nil? || value.is_a?(Symbol)
        value
      end

      def predicate(name)
        value = symbol(name)
        refuse("#{name}: must name a predicate, like :may_cancel?") unless value.nil? || value.end_with?("?")
        value
      end

      def one_of(name, allowed, default = nil)
        @options.fetch(name, default).tap { |value| refuse("#{name}: must be one of #{allowed.inspect}, not #{value.inspect}") unless value.in?(allowed) }
      end

      def refuse(reason) = raise(ArgumentError, "#{id}: #{reason}")

      public

      # Settles what depends on the route. Called once, by OperationRegistry.
      def apply_route!(method:, path_template:)
        @method = method
        @path_template = path_template
        @idempotency = @options.fetch(:idempotency, post_by_default)
        refuse("idempotency: must be :required, :optional or :none") unless @idempotency.in?(%i[required optional none])
        @rate = one_of(:rate, RATES, default_rate)
        @rule ||= default_rule
        @permission = @options.fetch(:permission, get? || !member? ? false : public_action.to_sym)

        validate_with_method!
        check_money
        self
      end

      private

      def post_by_default = method == "POST" && !secret? ? :optional : :none

      def default_rate
        return :money if @options[:idempotency] == :required
        return :write unless get?

        paginated? ? :list : :read
      end

      def default_rule
        return :api_show? if get?

        :create? if !member? && method == "POST"
      end

      def check_money
        refuse("idempotency: :required needs confirmation: :required") if idempotency == :required && !confirmed?
        refuse("idempotency: :required needs idempotency_resource:") if idempotency == :required && @idempotency_resource.nil?
        refuse("rate: :money and idempotency: :required go together") if (rate == :money) != (idempotency == :required)
        refuse("declare payment_amount: (a method, or :none)") if rate == :money && payment_amount.nil?
      end

    end
  end
end
