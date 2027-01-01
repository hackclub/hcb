# frozen_string_literal: true

module Api
  module V5
    # Writes API objects. Every field goes through one of these, so that the
    # record's own policy decides whether the caller sees it. A field they can't
    # see isn't written at all; null always means there's no value.
    module ApplicationHelper
      FILE_URL_LIFETIME = 15.minutes

      def v5_field(json, record, field, as: field)
        return unless policy_for(record:).field_visible?(field)

        json.set! as, v5_value(block_given? ? yield : record.public_send(field))
      end

      def v5_fields(json, record, *fields)
        fields.each { |field| v5_field(json, record, field) }
      end

      # Several fields that come and go together, as one nested object.
      def v5_group(json, record, field, as:, &)
        return unless policy_for(record:).field_visible?(field)

        json.set!(as, &)
      end

      # Always the related record's ID. Also the record itself when the caller asked
      # for it with `expand`, or null if they can't see it. Only one level deep.
      #
      # `related` is a user or organization most of the time, so the partial
      # defaults to the one for its model's public name.
      def v5_expand(json, record, name, related, partial: nil, field: nil, id: related&.public_id)
        policy = policy_for(record:)
        field ||= name == :organization && !policy.field_rules.key?(:organization_id) ? :event_id : :"#{name}_id"
        return unless policy.field_visible?(field)

        json.set! :"#{name}_id", id
        return if @v5_expanding || expand_names.exclude?(name.to_s)

        visible = related && allowed_to?(:api_show?, related)
        return json.set!(name, nil) unless visible

        @v5_expanding = true
        # Partials live at <collection>/_<object>, and take a local of that name
        partial ||= "api/v5/#{{ "User" => "users/user", "Event" => "organizations/organization" }.fetch(related.class.name)}"
        json.set!(name) { json.partial! partial, partial.split("/").last.to_sym => related }
      ensure
        @v5_expanding = false if visible
      end

      # Loads what deciding about many users needs in a fixed number of queries.
      def v5_preload_users(users)
        Authz::UserVisibility.preload(users.compact.uniq, viewer: policy_user) if defined?(Authz::UserVisibility)
      end

      # A file with a link that works without a token, for a while.
      def v5_file(json, key, attachment, record:, field:, variant: nil)
        return unless policy_for(record:).field_visible?(field)
        return json.set!(key, nil) unless attachment&.attached?

        json.set!(key) { v5_blob(json, variant ? attachment.variant(variant).processed.image.blob : attachment.blob) }
      end

      def v5_blob(json, blob)
        expires_at = FILE_URL_LIFETIME.from_now
        json.filename blob.filename.to_s
        json.content_type blob.content_type
        json.byte_size blob.byte_size
        json.url blob.url(expires_in: FILE_URL_LIFETIME, disposition: :attachment)
        json.url_expires_at v5_value(expires_at)
      end

      # What the caller can do to this object right now. Worked out from the same
      # declarations and rules that are enforced, so the two can't disagree.
      #
      # `extra` adds keys for operations on other types of object that act on this
      # one, each { rule:, scope:, with:, record: }. The scope defaults to the
      # object's own write scope.
      def v5_permissions(json, record, extra: {})
        return if policy_user.nil?

        operations = Api::V5::OperationRegistry.member_operations_for(current_operation.object).select(&:permission)
        write_scope = Api::V5::Openapi::Loader.read_scope(current_operation.object)&.sub(":read", ":write")

        json.permissions do
          operations.each { |operation| json.set! operation.permission, v5_available?(operation, record) }
          extra.each do |key, check|
            allowed = allowed_to?(check.fetch(:rule), check.fetch(:record, record), **check.slice(:with))
            json.set! key, api_access.scope?(check[:scope] || write_scope) && allowed
          end
        end
      end

      def v5_available?(operation, record)
        operation.scopes.all? { |scope| api_access.scope?(scope) } &&
          (!operation.first_party? || api_access.first_party?) &&
          operation.admin.nil? &&
          v5_feature_on?(operation, record) &&
          (operation.noop_if.nil? || !record.public_send(operation.noop_if)) &&
          (operation.state.nil? || record.public_send(operation.state)) &&
          allowed_to?(operation.rule, record)
      end

      def v5_feature_on?(operation, record)
        return true if operation.feature.nil?

        feature_enabled?(operation.feature, record.is_a?(Event) ? record : record.event, actor: operation.feature_actor)
      end

      # `as:` is the partial's local.
      def v5_list(json, page, partial:, as:)
        json.data(page.records) { |record| json.partial! partial, as => record }
        json.has_more page.has_more
        json.next_cursor page.next_cursor
      end

      # For jbuilder's own blocks, where a time isn't written through v5_field.
      def v5_value(value)
        case value
        when ActiveSupport::TimeWithZone, Time, DateTime then value.utc.iso8601(3)
        when Date then value.iso8601
        else value
        end
      end

    end
  end
end
