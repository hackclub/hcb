# frozen_string_literal: true

module Api
  module V5
    # A user's role in each of several organizations, in a fixed number of queries.
    # Agrees with Authz::Membership.role_at_least?.
    module OrganizationRoles
      Role = Data.define(:name, :inherited, :position)

      module_function

      # { event_id => Role }, without the organizations they have no role in.
      def for(user, events)
        return {} if user.nil?

        positions = OrganizerPosition.where(user:, event: events).index_by(&:event_id)
        ids = Authz::Membership::ROLES.index_with { |role| Authz::Membership.event_ids_with_role(user, role).to_set }

        events.each_with_object({}) do |event, roles|
          name = Authz::Membership::ROLES.reverse.find { |role| ids[role].include?(event.id) }
          next if name.nil?

          position = positions[event.id]
          roles[event.id] = Role.new(name:, inherited: position&.role != name, position: position&.sort_index)
        end
      end
    end
  end
end
