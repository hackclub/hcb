# frozen_string_literal: true

# == Schema Information
#
# Table name: admin_mcp_connections
#
#  id                   :bigint           not null, primary key
#  action_policies      :jsonb            not null
#  disconnected_at      :datetime
#  name                 :string           default("MCP Agent"), not null
#  pretend_is_not_admin :boolean          default(FALSE), not null
#  record_scopes        :jsonb            not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  api_token_id         :bigint
#  user_id              :bigint           not null
#
# Indexes
#
#  index_admin_mcp_connections_on_api_token_id  (api_token_id) UNIQUE
#  index_admin_mcp_connections_on_user_id       (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (api_token_id => api_tokens.id)
#  fk_rails_...  (user_id => users.id)
#
module AdminMcp
  class Connection < ApplicationRecord
    POLICY_MODES = %w[allow require_approval block].freeze
    SCOPE_KEYS = %w[event_ids card_grant_ids contract_ids].freeze

    belongs_to :user
    belongs_to :api_token, optional: true

    has_many :requests, class_name: "AdminMcp::Request", dependent: :destroy
    has_many :sensitive_grants, class_name: "AdminMcp::SensitiveGrant", dependent: :destroy
    has_many :tool_logs, class_name: "AdminMcp::ToolLog", dependent: :nullify

    scope :active, -> { where(disconnected_at: nil) }

    validates :name, presence: true
    validate :validate_action_policies
    validate :validate_record_scopes

    def self.find_or_create_for_token!(user:, token:, name: nil)
      find_or_create_by!(api_token: token) do |conn|
        conn.user = user
        detected = detect_client(user:, token:)
        conn.name = name.presence || (detected && !detected.unknown? ? detected.name : nil) || token.application&.name.presence || "MCP Agent"
      end
    rescue ActiveRecord::RecordNotUnique
      find_by!(api_token: token)
    end

    def self.detect_client(user:, token:)
      return McpService::Client::UNKNOWN unless token&.application_id.present?

      grant = Doorkeeper::AccessGrant
              .where(resource_owner_id: user.id, application_id: token.application_id)
              .order(created_at: :desc)
              .first
      return McpService::Client::UNKNOWN unless grant&.redirect_uri.present?

      McpService::Client.for_redirect_uri(grant.redirect_uri)
    end

    def client_info
      @client_info ||= self.class.detect_client(user:, token: api_token)
    end

    def active?
      disconnected_at.nil? && (api_token.nil? || api_token.accessible?)
    end

    def disconnected?
      disconnected_at.present?
    end

    # A14: One-click disconnect immediately stops new actions, revokes the token,
    # cancels all pending approval requests, and expires active sensitive grants.
    def disconnect!(actor: user)
      transaction do
        now = Time.current
        update!(disconnected_at: now)

        if api_token.present? && !api_token.revoked?
          api_token.revoke
          api_token.create_revoked_activity(owner: actor)
        end

        # Also revoke any unexchanged OAuth grants for this client/app (from mcp-connected-app-details)
        if api_token&.application_id.present?
          Doorkeeper::AccessGrant
            .where(application_id: api_token.application_id, resource_owner_id: user_id, revoked_at: nil)
            .find_each(&:revoke)
        end

        requests.where(status: "pending").find_each do |req|
          req.update!(
            status: "canceled",
            canceled_at: now,
            decision_note: "Canceled automatically when agent connection was disconnected by #{actor.name}"
          )
        end

        sensitive_grants.where("expires_at > ?", now).update_all(expires_at: now)
      end
    end

    # R6 + A2: User settings can tighten an action (allow -> require_approval -> block)
    # but can NEVER loosen an action past HCB's baseline classification.
    def effective_policy_for(action_name)
      action_def = AdminMcpService::ActionRegistry.find(action_name)
      return "block" unless action_def
      return "block" if action_def.prohibited?

      baseline = action_def.default_policy # "allow" only if internal & reversible; otherwise "require_approval"
      override = action_policies[action_name.to_s]
      return baseline if override.blank?

      stricter_policy(baseline, override)
    end

    def record_scoped?
      SCOPE_KEYS.any? { |k| Array(record_scopes[k]).any? }
    end

    def scoped_ids_for(key)
      Array(record_scopes[key.to_s]).map(&:to_i).reject(&:zero?).uniq
    end

    def allows_record_scope?(record)
      return true unless record_scoped?

      case record
      when Event
        allowed_ids = scoped_ids_for(:event_ids)
        allowed_ids.include?(record.id)
      when CardGrant
        cg_ids = scoped_ids_for(:card_grant_ids)
        ev_ids = scoped_ids_for(:event_ids)
        return cg_ids.include?(record.id) if cg_ids.any?
        return ev_ids.include?(record.event_id) if ev_ids.any?

        false
      when Contract
        c_ids = scoped_ids_for(:contract_ids)
        ev_ids = scoped_ids_for(:event_ids)
        return c_ids.include?(record.id) if c_ids.any?
        return ev_ids.include?(record.event&.id) if ev_ids.any?

        false
      else
        ev_ids = scoped_ids_for(:event_ids)
        return false if ev_ids.empty?

        event_ids_on_record = extract_event_ids(record)
        event_ids_on_record.any? && event_ids_on_record.all? { |id| ev_ids.include?(id) }
      end
    end

    private

    def extract_event_ids(record)
      ids = []
      ids << record.event_id if record.respond_to?(:event_id) && record.event_id.present?
      ids << record.source_event_id if record.respond_to?(:source_event_id) && record.source_event_id.present?
      if ids.empty? && record.respond_to?(:event) && record.event.present?
        ids << record.event.id
      end
      ids.compact.uniq
    end

    def stricter_policy(baseline, override)
      rank = { "allow" => 0, "require_approval" => 1, "block" => 2 }
      rank.fetch(override, 2) >= rank.fetch(baseline, 1) ? override : baseline
    end

    def validate_action_policies
      unless action_policies.is_a?(Hash)
        errors.add(:action_policies, "must be a JSON object")
        return
      end

      action_policies.each do |action_name, mode|
        unless POLICY_MODES.include?(mode.to_s)
          errors.add(:action_policies, "invalid mode '#{mode}' for #{action_name}")
          next
        end

        action_def = AdminMcpService::ActionRegistry.find(action_name)
        next unless action_def

        if mode.to_s == "allow" && action_def.default_policy != "allow"
          errors.add(:action_policies, "'#{action_name}' cannot be set to allow (requires approval in HCB per A2)")
        end
      end
    end

    def validate_record_scopes
      unless record_scopes.is_a?(Hash)
        errors.add(:record_scopes, "must be a JSON object")
        return
      end

      unknown_keys = record_scopes.keys.map(&:to_s) - SCOPE_KEYS
      errors.add(:record_scopes, "contains unsupported scope keys: #{unknown_keys.join(', ')}") if unknown_keys.any?
    end

  end
end
