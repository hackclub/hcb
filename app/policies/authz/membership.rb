# frozen_string_literal: true

module Authz
  # The one definition of org membership. OrganizerPosition.role_at_least?,
  # Authz rules and Authz list scopes all use it, so a list can't show an org
  # that the rules would refuse.
  #
  # reader:  a position of any role on the org or one of its ancestors
  # member:  a member or manager position on the org itself, or a manager
  #          position on an ancestor
  # manager: a manager position on the org or one of its ancestors
  #
  # Staff powers aren't membership. Callers check them themselves (Authz
  # policies with `staff?`), so the v4 API can require a token scope for them.
  module Membership
    ROLES = %w[reader member manager].freeze

    def self.role_at_least?(user, event, role)
      role = check_role!(role)
      return false if user.nil? || event.nil?

      case role
      when "reader" then event.ancestor_organizer_positions.reader_access.exists?(user:)
      when "member"
        event.organizer_positions.member_access.exists?(user:) ||
          event.ancestor_organizer_positions.manager_access.exists?(user:)
      when "manager" then event.ancestor_organizer_positions.manager_access.exists?(user:)
      end
    end

    # The orgs where `user` holds at least `role`, as a relation.
    def self.events_where(user, role)
      role = check_role!(role)
      return ::Event.none if user.nil?

      positions = ::OrganizerPosition.where(user:)
      case role
      when "reader" then ::Event.where(id: ::Event.self_and_descendant_ids(positions.reader_access.select(:event_id)))
      when "member"
        ::Event.where(id: positions.member_access.select(:event_id))
               .or(::Event.where(id: ::Event.self_and_descendant_ids(positions.manager_access.select(:event_id))))
      when "manager" then ::Event.where(id: ::Event.self_and_descendant_ids(positions.manager_access.select(:event_id)))
      end
    end

    def self.check_role!(role)
      role.to_s.tap { |name| raise ArgumentError, "unknown role #{role.inspect}" unless ROLES.include?(name) }
    end
    private_class_method :check_role!
  end
end
