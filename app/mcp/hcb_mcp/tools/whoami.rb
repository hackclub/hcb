# frozen_string_literal: true

module HcbMcp
  module Tools
    class Whoami < BaseTool
      tool_name "whoami"
      title "Current HCB user"
      description "Shows which HCB account this assistant is connected to and what it's allowed to do. Call this first to confirm you're working in the right account."
      requires_scope "users:read"
      annotations(**Schemas::READ_ONLY, title: "Current HCB user")
      output_schema(
        type: "object",
        properties: {
          id: { type: "string", description: "User ID (usr_…)." },
          name: { type: "string" },
          email: { type: "string" },
          scopes: { type: "array", items: { type: "string" }, description: "What this connection may do." },
        },
        required: %w[id name email scopes],
      )

      def call
        Serializer.user(current_user, scopes: context.api_token.scopes.to_a)
      end

    end
  end
end
