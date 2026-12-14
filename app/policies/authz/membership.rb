# frozen_string_literal: true

module Authz
  # Org roles, for rules and list scopes alike. Staff aren't members; callers
  # check staff themselves.
  #
  # reader:  any position on the org or an ancestor
  # member:  a member or manager position on the org, or manager on an ancestor
  # manager: a manager position on the org or an ancestor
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
