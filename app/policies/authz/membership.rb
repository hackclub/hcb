# frozen_string_literal: true

module Authz
  # Org roles. Staff aren't members; callers check staff themselves.
  #
  # reader:  any position on the org or an ancestor
  # member:  a member or manager position on the org, or manager on an ancestor
  # manager: a manager position on the org or an ancestor
  module Membership
    ROLES = %w[reader member manager].freeze

    # Answers last for the request or job, in Current.role_at_least_cache,
    # until an organizer position is saved, deleted or rolled back, or an
    # organization moves to another parent.
    def self.role_at_least?(user, event, role)
      role = check_role!(role)
      return false if user.nil? || event.nil?
      # Members who ran out their grace period to enable two-factor
      # authentication keep their position but lose access until they enable it.
      return false if event.two_factor_authentication_overdue_for?(user)

      cache = (Current.role_at_least_cache ||= {})
      parent_key = event.has_attribute?(:parent_id) ? event.parent_id : :unloaded
      key = [user.id, event.id, parent_key, role]
      return cache[key] if cache.key?(key)

      cache[key] = lookup(user, event, role)
    end

    def self.lookup(user, event, role)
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
    private_class_method :lookup, :check_role!
  end
end
