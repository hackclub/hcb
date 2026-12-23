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
#  token_digest         :string           not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  user_id              :bigint           not null
#
# Indexes
#
#  index_admin_mcp_connections_on_token_digest  (token_digest) UNIQUE
#  index_admin_mcp_connections_on_user_id       (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#
module AdminMcp
  class Connection < ApplicationRecord
    belongs_to :user
    has_many :approval_batches, inverse_of: :connection
    has_many :audit_logs, inverse_of: :connection
    has_many :tool_call_logs, inverse_of: :connection

    validates :name, :token_digest, presence: true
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

    def disconnect!
      with_lock do
        now = Time.current
        update!(revoked_at: now) unless revoked_at?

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
      unless action_permissions.is_a?(Hash) && action_permissions.values.all? { |value| value.in?(%w[allow require_approval block]) }
        errors.add(:action_permissions, :invalid)
      end
      errors.add(:scoped_records, :invalid) unless scoped_records.is_a?(Hash)
    end

  end
end
