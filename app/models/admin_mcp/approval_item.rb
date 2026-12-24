# frozen_string_literal: true

# == Schema Information
#
# Table name: admin_mcp_approval_items
#
#  id                  :bigint           not null, primary key
#  action_name         :string           not null
#  depends_on_position :integer
#  error_message       :text
#  executed_at         :datetime
#  parameters          :jsonb            not null
#  position            :integer          default(0), not null
#  result              :jsonb            not null
#  risk_level          :string           default("routine"), not null
#  risk_reasons        :jsonb            not null
#  status              :string           default("pending"), not null
#  summary             :string           not null
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#  batch_id            :bigint           not null
#  target_id           :bigint
#  target_type         :string
#
# Indexes
#
#  index_admin_mcp_approval_items_on_batch_id  (batch_id)
#
# Foreign Keys
#
#  fk_rails_...  (batch_id => admin_mcp_approval_batches.id)
#
module AdminMcp
  class ApprovalItem < ApplicationRecord
    belongs_to :batch, class_name: "AdminMcp::ApprovalBatch", inverse_of: :items

    enum :risk_level, { routine: "routine", elevated: "elevated", high: "high" }, validate: true
    enum :status, {
      pending: "pending",
      succeeded: "succeeded",
      deferred: "deferred",
      failed: "failed",
      skipped_dependency: "skipped_dependency",
      rejected: "rejected",
      canceled: "canceled",
    }, validate: true

    def reported_status
      succeeded? && result["outcome"] == "deferred_external_provider" ? "deferred" : status
    end

    validates :action_name, :summary, presence: true
    validates :depends_on_position, numericality: { only_integer: true, greater_than_or_equal_to: 0, less_than: :position }, allow_nil: true

  end
end
