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
        paginated sortable expand rule state noop_if permission payment_amount feature organization
      ].freeze

      attr_reader :action, :id, :controller, :scope, :also_requires, :confirmation, :idempotency, :mcp_reason, :rate,
                  :expand, :rule, :state, :noop_if, :permission, :payment_amount, :feature, :organization,
                  :method, :path_template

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
        check_scopes
        check_secret if secret?
      end

      # Settles what depends on the route. Called once, by OperationRegistry.
      def apply_route!(method:, path_template:)
        @method = method
        @path_template = path_template
        @idempotency = one_of(:idempotency, %i[required optional none], method == "POST" && !secret? ? :optional : :none)
        @rate = one_of(:rate, RATES, default_rate)
        @rule ||= default_rule
        @permission = @options.fetch(:permission, get? || !member? ? false : public_action.to_sym)

        get? ? check_read : check_write
        check_money
        self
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
      def confirmed? = confirmation == :required

      def get? = method == "GET"
      # Acts on one record, named in the path or by being the caller's own
      def member? = path_template.include?("{id}") || Openapi::Loader.singleton?(resource)

      # Every scope a token needs
      def scopes = [scope, also_requires].compact

      def idempotency_resource = @idempotency_resource&.constantize

      # From the documentation
      def documentation = Openapi::Loader.operation(id) || {}
      def summary = documentation["summary"]
      def description = documentation["description"]
      def keywords = documentation["keywords"] || []

      private

      def assign_options
        @anonymous = flag(:anonymous)
        @secret = flag(:secret)
        @first_party = flag(:first_party) || @secret
        @paginated = flag(:paginated)
        @sortable = flag(:sortable)
        @expand = (@options[:expand] || {}).transform_keys(&:to_s).freeze
        @feature = symbol(:feature)
        @organization = one_of(:organization, %i[required path none], :required)
        @also_requires = one_of(:also_requires, [nil, "payment_details:read"])
        @state = predicate(:state)
        @noop_if = predicate(:noop_if)
        @rule = symbol(:rule)
        @payment_amount = symbol(:payment_amount)
        @idempotency_resource = @options[:idempotency_resource]&.to_s
        @confirmation = @options[:confirmation]
        @mcp = !@first_party && @options.fetch(:mcp, true)
        @mcp_reason = @options[:mcp_reason] || ("Only HCB's own apps can use this." if @first_party)
      end

      def check_scopes
        refuse("say why with mcp_reason:") if !mcp? && mcp_reason.blank?
        return if scope == :none && resource.in?(%w[token openapi])

        [scope, *expand.values].each do |name|
          refuse("#{name.inspect} isn't a registered scope") unless Openapi::Loader.scopes.include?(name)
        end
      end

      def check_secret
        refuse("a secret can't be confirmed or idempotent") if @options.values_at(:confirmation, :idempotency).any? { |value| value&.!= :none }
        refuse("a secret is rate: :write") unless @options.fetch(:rate, :write) == :write
        @confirmation = :none
      end

      def check_read
        refuse("a GET can't ask for confirmation") if confirmation
        refuse("only a POST can return a secret") if secret?
        refuse("only a POST can have an idempotency key") if idempotency != :none
      end

      def check_write
        refuse("declare confirmation: :required or :none") unless confirmation.in?(%i[required none])
        refuse("only a GET can be anonymous") if anonymous?
        refuse("only a GET can be paginated") if paginated?
        refuse("declare rule:") if rule.nil? && member?
        return if method == "POST"

        refuse("only a POST can return a secret") if secret?
        refuse("only a POST can have an idempotency key") if idempotency != :none
      end

      def check_money
        required = idempotency == :required
        refuse("rate: :money and idempotency: :required go together") if (rate == :money) != required
        return unless required

        refuse("idempotency: :required needs confirmation: :required") unless confirmed?
        refuse("idempotency: :required needs idempotency_resource:") if @idempotency_resource.nil?
        refuse("declare payment_amount: (a method, or :none)") if payment_amount.nil?
      end

      def default_rate
        return :money if idempotency == :required
        return :write unless get?

        paginated? ? :list : :read
      end

      # Reads ask for `api_show?`, so that what v5 shows is decided apart from the
      # website's `show?`.
      def default_rule
        return :api_show? if get?

        :create? if !member? && method == "POST"
      end

      def flag(name) = one_of(name, [true, false], false)

      def one_of(name, allowed, default = nil)
        value = @options.fetch(name, default)
        refuse("#{name}: must be one of #{allowed.inspect}, not #{value.inspect}") unless value.in?(allowed)
        value
      end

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

      def refuse(reason) = raise(ArgumentError, "#{id}: #{reason}")

    end
  end
end
