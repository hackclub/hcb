# frozen_string_literal: true

module HcbMcp
  module Tools
    class ListOrganizations < BaseTool
      tool_name "list_organizations"
      title "List organizations"
      description "Lists the HCB organizations you're a member of, with their IDs (org_…) and your role. Use an ID to look at one organization's transactions."
      requires_scope "organizations:read"
      annotations(**Schemas::READ_ONLY, title: "List organizations")
      output_schema(
        type: "object",
        properties: { organizations: { type: "array", items: Schemas::ORGANIZATION } },
        required: ["organizations"],
      )

      def call
        events = current_user.events.not_hidden.order("organizer_positions.created_at DESC")

        { organizations: events.map { |event| Serializer.organization(event, user: current_user) } }
      end

    end
  end
end
