# frozen_string_literal: true

module HcbMcp
  module Tools
    # Every HCB MCP tool runs as the token's user, with both of the v4 API's
    # checks: the token's scopes (`requires_scope`) and Pundit policies (the
    # same ones the website uses). Failures the assistant can act on (a missing
    # transaction, no access, a bad file) come back as tool errors with a
    # message, per the MCP spec, rather than protocol errors.
    class BaseTool < MCP::Tool
      class Error < StandardError; end

      MAX_PER_PAGE = 50
      DEFAULT_PER_PAGE = 25

      PAGINATION_PROPERTIES = {
        page: { type: "integer", minimum: 1, description: "Page number, starting at 1." },
        per_page: { type: "integer", minimum: 1, maximum: MAX_PER_PAGE, description: "Results per page (default #{DEFAULT_PER_PAGE}, max #{MAX_PER_PAGE})." },
      }.freeze

      class << self
        attr_reader :required_scope

        def requires_scope(scope)
          @required_scope = scope
        end

        def inherited(subclass)
          super
          subclass.instance_variable_set(:@required_scope, @required_scope)
        end

        def call(server_context:, **arguments)
          context = server_context[:hcb]
          raise Error, "Not authenticated" unless context&.authenticated?

          unless required_scope.nil? || context.scope?(required_scope)
            raise Error, "This connection wasn't granted the #{required_scope} permission. Disconnect HCB from your AI assistant and connect it again to grant it."
          end

          result = PaperTrail.request(whodunnit: context.user.id.to_s, controller_info: { api_token_id: context.api_token.id }) do
            new(context, arguments).call
          end
          HcbMcp::Onboarding.track(context.user, :tool_called, application: context.application)

          MCP::Tool::Response.new([{ type: "text", text: result.to_json }], structured_content: result)
        rescue Error => e
          error_response(e.message)
        rescue ActiveRecord::RecordNotFound
          error_response("Not found. Check the ID: transactions start with txn_, organizations with org_, and receipts with rct_.")
        rescue Pundit::NotAuthorizedError
          error_response("You don't have access to that on HCB.")
        rescue ActiveRecord::RecordInvalid => e
          error_response(e.record.errors.full_messages.to_sentence)
        end

        def error_response(message)
          MCP::Tool::Response.new([{ type: "text", text: message }], error: true)
        end

      end

      attr_reader :context, :arguments

      def initialize(context, arguments)
        super()
        @context = context
        @arguments = arguments
      end

      def call
        raise NotImplementedError
      end

      private

      def current_user
        context.user
      end

      def authorize(record, query, policy_class: nil)
        policy = policy_class ? policy_class.new(context.pundit_user, record) : Pundit.policy!(context.pundit_user, record)
        raise Pundit::NotAuthorizedError unless policy.public_send(query)

        record
      end

      def find_transaction(id)
        hcb_code = HcbCode.find_by_public_id(id.to_s.strip) || raise(ActiveRecord::RecordNotFound)
        authorize(hcb_code, :show?)
      end

      def find_organization(id)
        id = id.to_s.strip
        event = Event.find_by_public_id(id) || Event.find_by(slug: id) || raise(ActiveRecord::RecordNotFound)
        authorize(event, :show_in_v4?)
      end

      def page
        [arguments[:page].to_i, 1].max
      end

      def per_page
        (arguments[:per_page] || DEFAULT_PER_PAGE).to_i.clamp(1, MAX_PER_PAGE)
      end

      # Pages `relation` with one extra row to tell whether there's more.
      def paginate(relation)
        rows = relation.offset((page - 1) * per_page).limit(per_page + 1).to_a

        [rows.first(per_page), rows.size > per_page ? page + 1 : nil]
      end

      def transaction_items(relation)
        relation.strict_loading(false).where.associated(:hcb_code).preload(
          hcb_code: [:canonical_pending_transactions, :canonical_transactions],
          primary_ledger: [:event, { card_grant: :event }],
        )
      end

    end
  end
end
