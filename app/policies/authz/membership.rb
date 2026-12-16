# frozen_string_literal: true

module Authz
  # Org roles. Staff aren't members; callers check staff themselves.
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

    def self.check_role!(role)
      role.to_s.tap { |name| raise ArgumentError, "unknown role #{role.inspect}" unless ROLES.include?(name) }
    end
    private_class_method :check_role!
  end
end
