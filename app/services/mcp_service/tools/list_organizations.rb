# frozen_string_literal: true

module McpService
  module Tools
    class ListOrganizations < Base
      tool_name "list_organizations"
      title "List organizations"
      description "Lists the HCB organizations you're a member of, with your role and each organization's available balance. Use an organization's `id` or `slug` with the other tools."
      input_schema(properties: {})
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(context)
          positions = context.user.organizer_positions
                             .where.not(event_id: context.user.events_locked_out_for_two_factor_authentication.select(:id))
                             .joins(:event).merge(Event.not_hidden)
                             .includes(event: :parent)
                             .order(created_at: :desc)

          {
            organizations: positions.map do |position|
              Serializer.organization(position.event, role: position.role, include_balance: true)
            end
          }
        end

      end

    end
  end
end
