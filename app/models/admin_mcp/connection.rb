# frozen_string_literal: true

# == Schema Information
#
# Table name: admin_mcp_connections
#
#  id                   :bigint           not null, primary key
#  action_permissions   :jsonb            not null
#  last_used_at         :datetime
#  name                 :string           not null
#  pretend_is_not_admin :boolean          default(FALSE), not null
#  revoked_at           :datetime
#  scoped_records       :jsonb            not null
#  token_digest         :string
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  oauth_application_id :bigint
#  user_id              :bigint           not null
#
# Indexes
#
#  idx_on_user_id_oauth_application_id_8b2c8ea192  (user_id,oauth_application_id) UNIQUE WHERE (oauth_application_id IS NOT NULL)
#  index_admin_mcp_connections_on_token_digest     (token_digest) UNIQUE
#  index_admin_mcp_connections_on_user_id          (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#
module AdminMcp
  class Connection < ApplicationRecord
    SCOPE_KEYS = %w[event_ids card_grant_ids contract_ids user_ids].freeze
    belongs_to :user
    belongs_to :oauth_application, class_name: "Doorkeeper::Application", optional: true
    has_many :approval_batches, inverse_of: :connection
    has_many :audit_logs, inverse_of: :connection
    has_many :tool_call_logs, inverse_of: :connection
    has_many :resource_subscriptions, inverse_of: :connection, dependent: :delete_all

    validates :name, presence: true
    validates :token_digest, presence: true, unless: :oauth_application_id?
    validate :validate_settings

    scope :active, -> { where(revoked_at: nil) }

    def self.generate_for(user:, name:, pretend_is_not_admin: false, action_permissions: {}, scoped_records: {})
      raw_token = "hcb_amcp_#{SecureRandom.hex(32)}"
      connection = create!(user:, name:, token_digest: Digest::SHA256.hexdigest(raw_token), pretend_is_not_admin:, action_permissions:, scoped_records:)

      [connection, raw_token]
    end

    def self.authenticate(raw_token)
      return unless raw_token.is_a?(String) && raw_token.match?(/\Ahcb_amcp_[0-9a-f]{64}\z/)

      connection = active.includes(:user).find_by(token_digest: Digest::SHA256.hexdigest(raw_token))
      connection unless connection.nil? || connection.user.locked?
    end

    def self.for_oauth_token(token)
      return unless token&.accessible? && token.admin_mcp? && token.user && !token.user.locked? && token.application

      connection = create_with(name: token.application.name).find_or_create_by!(user_id: token.user_id, oauth_application_id: token.application_id)
      connection unless connection.revoked_at?
    end

    def disconnect!
      with_lock do
        now = Time.current
        update!(revoked_at: now) unless revoked_at?
        if oauth_application_id?
          user.api_tokens.where(application_id: oauth_application_id).with_admin_mcp_scope.not_revoked.update_all(revoked_at: now)
        end
        resource_subscriptions.delete_all

        approval_batches.pending.lock.find_each do |batch|
          batch.items.pending.update_all(status: "canceled", error_message: "Agent connection disconnected", updated_at: now)
          batch.update!(status: "canceled", decided_at: now)
        end
      end
    end

    def effective_pretend_not_admin?
      user.pretend_is_not_admin? || pretend_is_not_admin?
    end

    private

    def validate_settings
      unless action_permissions.is_a?(Hash) && action_permissions.all? { |name, value|
        AdminMcp::ActionRegistry.action_names.include?(name) && value.in?(%w[allow require_approval block])
      }
        errors.add(:action_permissions, :invalid)
      end
      unless scoped_records.is_a?(Hash) && scoped_records.all? { |key, ids|
        key.in?(SCOPE_KEYS) && ids.is_a?(Array) && ids.all?(Integer)
      }
        errors.add(:scoped_records, :invalid)
      end
    end

  end
end
