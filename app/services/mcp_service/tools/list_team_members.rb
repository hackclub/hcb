# frozen_string_literal: true

module McpService
  module Tools
    class ListTeamMembers < Base
      tool_name "list_team_members"
      title "List team members"
      description <<~DESCRIPTION.squish
        Lists the members of an organization's team, newest first, with each member's name, email,
        role (manager, member, or reader) and whether they're a signee on the organization's contract.
      DESCRIPTION
      input_schema(
        properties: {
          organization_id: { type: "string", description: "The organization's ID (org_...) or slug, from list_organizations." }
        },
        required: ["organization_id"]
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(context, organization_id:)
          event = find_organization!(organization_id)
          context.authorize!(event, :show_in_v4?)

          positions = event.organizer_positions.includes(:user).order(created_at: :desc)

          {
            organization: Serializer.organization(event),
            members: positions.map { |position| Serializer.team_member(position) }
          }
        end

      end

    end
  end
end
