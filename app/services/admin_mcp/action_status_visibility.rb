# frozen_string_literal: true

module AdminMcp
  module ActionStatusVisibility
    ACCESS_LEVELS = %w[user auditor admin superadmin].freeze
    HISTORY_KEY = "status_target_access"

    module_function

    def readable?(record, context:)
      subject = ActionRegistry.scope_record(record.is_a?(Comment) ? record.commentable : record)
      return false unless subject && context.record_in_scope?(subject)
      return false if record.is_a?(Disbursement) && ![record.source_event, record.event].all? { |event| Records.readable?(event, context:) }

      if subject == record
        Records.readable?(record, context:)
      else
        context.authz.allowed_to?(:show?, record) && Records.readable?(subject, context:)
      end
    rescue ActionPolicy::NotFound, ActionPolicy::UnknownRule
      context.staff_read? && context.connection.scoped_records.blank?
    end

    def capture(target, context:)
      return unless target && readable?(target, context:)

      {
        "target"       => [target.class.name, target.id],
        "access_level" => context.user.access_level,
        "scopes"       => context.connection.scoped_records,
        "memberships"  => memberships(context.user),
      }
    end

    def retain?(snapshot, item, context:)
      return false unless snapshot && item.succeeded? && item.batch.connection_id == context.connection.id
      return false unless snapshot.fetch("target") == [item.target_type, item.target_id]
      return false unless ACCESS_LEVELS.index(context.user.access_level) >= ACCESS_LEVELS.index(snapshot.fetch("access_level"))

      current_scopes = context.connection.scoped_records
      original_scopes = snapshot.fetch("scopes")
      return false unless current_scopes.blank? ||
                          (current_scopes.keys.sort == original_scopes.keys.sort &&
                            original_scopes.all? { |type, ids| (ids - current_scopes.fetch(type)).empty? })

      current_memberships = memberships(context.user)
      snapshot.fetch("memberships").all? do |event_id, role|
        current_role = current_memberships[event_id]
        current_role && OrganizerPosition.roles.fetch(current_role) >= OrganizerPosition.roles.fetch(role)
      end
    end

    def memberships(user)
      user.organizer_positions.pluck(:event_id, :role).to_h.stringify_keys
    end

  end
end
