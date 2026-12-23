# frozen_string_literal: true

module Authz
  # Org roles. Staff aren't members; callers check staff themselves.
  #
  # reader:  any position on the org or an ancestor
  # member:  a member, manager or owner position on the org, or manager or owner
  #          on an ancestor
  # manager: a manager or owner position on the org or an ancestor
  # owner:   an owner position on the org itself. Ownership comes from signing
  #          that org's fiscal sponsorship contract, so it is never inherited.
  module Membership
    ROLES = %w[reader member manager owner].freeze

    # Answers last for the request or job, in Current.role_at_least_cache,
    # until an organizer position is saved, deleted or rolled back, or an
    # organization moves to another parent.
    def self.role_at_least?(user, event, role)
      role = check_role!(role)
      return false if user.nil? || event.nil?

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
      when "owner" then event.organizer_positions.owner_access.exists?(user:)
      end
    end

    def self.check_role!(role)
      role.to_s.tap { |name| raise ArgumentError, "unknown role #{role.inspect}" unless ROLES.include?(name) }
    end
    private_class_method :lookup, :check_role!
  end
end
