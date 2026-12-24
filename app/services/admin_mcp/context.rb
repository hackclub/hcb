# frozen_string_literal: true

module AdminMcp
  class Context
    ACTION_POLICIES = {
      prohibited: "block",
      requires_approval: "require_approval",
      internal_reversible: "allow",
    }.freeze
    POLICY_RANK = { "allow" => 1, "require_approval" => 2, "block" => 3 }.freeze

    attr_reader :connection, :user

    def initialize(connection:, user: connection.user, base_url: nil)
      @connection = connection
      @user = user
      @base_url = base_url
    end

    def effective_user
      return user unless connection.effective_pretend_not_admin? && !user.pretend_is_not_admin?

      @effective_user ||= User.find(user.id).tap do |copy|
        copy.pretend_is_not_admin = true
        copy.readonly!
      end
    end

    def authz = Authz.for(effective_user)

    def staff_read? = effective_user.auditor?
    def staff_write? = effective_user.admin?

    def dashboard_url(path)
      base = @base_url || Rails.application.routes.url_helpers.root_url.chomp("/")
      "#{base}#{path}"
    end

    def approval_url(batch)
      dashboard_url(Rails.application.routes.url_helpers.admin_mcp_approval_path(batch))
    end

    def record_in_scope?(record)
      return true if connection.scoped_records.blank?

      case record
      when Event then includes_id?("event_ids", record.id)
      when CardGrant then includes_id?("card_grant_ids", record.id) || includes_id?("event_ids", record.event_id)
      when Disbursement then includes_id?("event_ids", record.source_event_id) || includes_id?("event_ids", record.event_id)
      when Contract
        if connection.scoped_records.key?("contract_ids")
          includes_id?("contract_ids", record.id)
        else
          includes_id?("event_ids", Records.event_for(record)&.id)
        end
      when User then includes_id?("user_ids", record.id)
      when CanonicalTransaction then includes_id?("event_ids", record.event&.id)
      else
        id = record.respond_to?(:event_id) ? record.event_id : Records.event_for(record)&.id
        includes_id?("event_ids", id)
      end
    end

    def allowed_to_read?(record, query = :show?)
      record_in_scope?(record) && authz.allowed_to?(query, record)
    end

    def effective_action_policy(action_name, hcb_classification)
      baseline = ACTION_POLICIES.fetch(hcb_classification)
      preference = connection.action_permissions[action_name.to_s]

      POLICY_RANK.fetch(preference, 0) > POLICY_RANK.fetch(baseline) ? preference : baseline
    end

    private

    def includes_id?(key, id)
      ids = connection.scoped_records[key]
      id.present? && ids.is_a?(Array) && ids.include?(id)
    end

  end
end
