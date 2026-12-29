# frozen_string_literal: true

# == Schema Information
#
# Table name: admin_mcp_tool_logs
#
#  id                :bigint           not null, primary key
#  arguments_summary :jsonb            not null
#  duration_ms       :integer
#  error_code        :string
#  error_message     :text
#  gap_report        :jsonb
#  intent            :text
#  is_retry          :boolean          default(FALSE), not null
#  operations        :jsonb            not null
#  record_count      :integer
#  status            :string           default("ok"), not null
#  tool_name         :string           not null
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#  connection_id     :bigint
#  session_trace_id  :string
#  user_id           :bigint           not null
#
# Indexes
#
#  index_admin_mcp_tool_logs_on_connection_id           (connection_id)
#  index_admin_mcp_tool_logs_on_session_trace_id        (session_trace_id)
#  index_admin_mcp_tool_logs_on_status                  (status)
#  index_admin_mcp_tool_logs_on_user_id                 (user_id)
#  index_admin_mcp_tool_logs_on_user_id_and_created_at  (user_id,created_at)
#
# Foreign Keys
#
#  fk_rails_...  (connection_id => admin_mcp_connections.id)
#  fk_rails_...  (user_id => users.id)
#
module AdminMcp
  class ToolLog < ApplicationRecord
    STATUSES = %w[ok approval_required blocked error].freeze

    belongs_to :connection, class_name: "AdminMcp::Connection", optional: true
    belongs_to :user

    validates :tool_name, presence: true
    validates :status, inclusion: { in: STATUSES }

    scope :recent, -> { order(created_at: :desc) }
    scope :errors, -> { where(status: "error") }
    scope :retries, -> { where(is_retry: true) }
    scope :with_gaps, -> { where.not(gap_report: nil) }
    scope :for_trace, ->(trace_id) { where(session_trace_id: trace_id).order(:created_at) }

  end
end
