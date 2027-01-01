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

      cache = (Current.role_at_least_cache ||= {})
      parent_key = event.has_attribute?(:parent_id) ? event.parent_id : :unloaded
      key = [user.id, event.id, parent_key, role]
      return cache[key] if cache.key?(key)

      # Already worked out for every organization, when a list was scoped by it
      all = cache[[:event_ids, user.id, role]]
      cache[key] = all ? all.include?(event.id) : lookup(user, event, role)
    end

    # The IDs of every organization where `role_at_least?` is true for the user,
    # in one query, for scoping a list. `within` narrows it to a set of IDs, such
    # as the organizations an API token is limited to.
    def self.event_ids_with_role(user, role, within: nil)
      role = check_role!(role)
      return [] if user.nil?

      cache = (Current.role_at_least_cache ||= {})
      ids = cache[[:event_ids, user.id, role]] ||= begin
        positions = OrganizerPosition.where(user:)
        roots = (role == "reader" ? positions.reader_access : positions.manager_access).select(:event_id)
        events = Event.where(id: Event.self_and_descendant_ids(roots))
        events = events.or(Event.where(id: positions.member_access.select(:event_id))) if role == "member"
        events.reorder(nil).pluck(:id)
      end

      within ? ids.select { |id| within.include?(id) } : ids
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
