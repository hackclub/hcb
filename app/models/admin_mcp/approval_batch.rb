# frozen_string_literal: true

# == Schema Information
#
# Table name: admin_mcp_approval_batches
#
#  id                   :bigint           not null, primary key
#  agent_reason         :text             not null
#  decided_at           :datetime
#  idempotency_key      :string           not null
#  kind                 :string           default("action"), not null
#  rejection_reason     :text
#  risk_level           :string           default("routine"), not null
#  risk_reasons         :jsonb            not null
#  status               :string           default("pending"), not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  approved_by_user_id  :bigint
#  connection_id        :bigint           not null
#  requested_by_user_id :bigint           not null
#
# Indexes
#
#  idx_on_connection_id_idempotency_key_32914d90e5           (connection_id,idempotency_key) UNIQUE
#  index_admin_mcp_approval_batches_on_approved_by_user_id   (approved_by_user_id)
#  index_admin_mcp_approval_batches_on_connection_id         (connection_id)
#  index_admin_mcp_approval_batches_on_requested_by_user_id  (requested_by_user_id)
#
# Foreign Keys
#
#  fk_rails_...  (approved_by_user_id => users.id)
#  fk_rails_...  (connection_id => admin_mcp_connections.id)
#  fk_rails_...  (requested_by_user_id => users.id)
#
module AdminMcp
  class ApprovalBatch < ApplicationRecord
    belongs_to :connection, inverse_of: :approval_batches
    belongs_to :requested_by_user, class_name: "User"
    belongs_to :approved_by_user, class_name: "User", optional: true

    has_many :items, class_name: "AdminMcp::ApprovalItem", foreign_key: :batch_id, inverse_of: :batch, dependent: :destroy

    enum :kind, { action: "action", sensitive_data: "sensitive_data", server_improvement: "server_improvement" }, validate: true
    enum :status, {
      pending: "pending",
      approved: "approved",
      rejected: "rejected",
      partially_failed: "partially_failed",
      failed: "failed",
      canceled: "canceled",
    }, validate: true
    enum :risk_level, { routine: "routine", elevated: "elevated", high: "high" }, validate: true

    validates :idempotency_key, :agent_reason, presence: true
    validate :sensitive_approval_belongs_to_connection_user, if: -> { sensitive_data? && approved? }

    def reviewer_allowed?(user)
      !sensitive_data? || user.id == connection.user_id
    end

    private

    def sensitive_approval_belongs_to_connection_user
      unless approved_by_user_id == connection.user_id
        errors.add(:approved_by_user, "must own the connection for sensitive data sharing")
      end
    end

  end
end
