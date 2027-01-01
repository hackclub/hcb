# frozen_string_literal: true

module Authz
  # Whether someone may see another user's name and picture, and nothing else
  # about them. Used by the v5 API.
  #
  # A source names users for a reason of their own doing: they joined, asked to
  # join, signed in to claim a grant. A row someone can make with just an email
  # address, like an invitation, must never be one. It would turn the address into
  # a name.
  module UserVisibility
    class << self
      # People linked to organizations. The block gets user IDs and the IDs of the
      # organizations the viewer belongs to, and gives a relation that selects the
      # user IDs that match.
      def register_source(name, &block) = sources[name] = block

      # People named on a record the viewer can see. The block gets user IDs,
      # `viewer:` and `api:`, and has to go through the record's own list scope.
      def register_record_source(name, &block) = record_sources[name] = block

      def visible?(target, viewer:, api: nil)
        cache = (Current.user_visibility ||= {})
        key = [viewer&.id, target.id]
        preload([target], viewer:, api:) unless cache.key?(key)

        cache.fetch(key)
      end

      # Decides about many at once, in a fixed number of queries.
      def preload(targets, viewer:, api: nil)
        cache = (Current.user_visibility ||= {})
        targets = targets.uniq.reject { |target| cache.key?([viewer&.id, target.id]) }
        return if targets.empty?

        visible = visible_ids(targets, viewer, api)
        targets.each { |target| cache[[viewer&.id, target.id]] = visible.include?(target.id) }
      end

      private

      def visible_ids(targets, viewer, api)
        ids = Set.new
        ids.merge(targets.select { |target| target == viewer || staff?(target) }.map(&:id)) if viewer
        pending = ->(found) { targets.map(&:id) - found.to_a }

        ids.merge(OrganizerPosition.where(user_id: pending.call(ids), event_id: Event.publicly_visible.reorder(nil).select(:id)).pluck(:user_id)) if pending.call(ids).any?
        return ids if viewer.nil? || pending.call(ids).empty?

        event_ids = organizations_of(viewer, api)
        ids.merge(union(sources.values.map { |source| source.call(pending.call(ids), event_ids) })) if event_ids.any?
        ids.merge(union(record_sources.values.map { |source| source.call(pending.call(ids), viewer:, api:) })) if pending.call(ids).any?
        ids
      end

      # It ignores "pretend not to be admin", like the badge on the website
      def staff?(user) = user.admin_override_pretend? || user.id == User::SYSTEM_USER_ID

      # The viewer's organizations and the ones above them.
      def organizations_of(viewer, api)
        ids = Membership.event_ids_with_role(viewer, :reader, within: api&.allowed_event_ids)
        above = ids
        ids |= above while (above = Event.unscoped.where(id: above).where.not(parent_id: nil).distinct.pluck(:parent_id) - ids).any?
        ids
      end

      def union(relations)
        return [] if relations.empty?

        User.connection.select_values(relations.map { |relation| "(#{relation.reorder(nil).to_sql})" }.join(" UNION ")).map(&:to_i)
      end

      def sources
        load_registrations
        @sources ||= {}
      end

      def record_sources
        load_registrations
        @record_sources ||= {}
      end

      def load_registrations = ::Api::V5::Registrations.load!

    end

  end
end
