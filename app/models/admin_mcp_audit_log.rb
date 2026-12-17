# frozen_string_literal: true

# == Schema Information
#
# Table name: admin_mcp_audit_logs
#
#  id            :bigint           not null, primary key
#  arguments     :jsonb            not null
#  byte_size     :integer
#  duration_ms   :integer
#  error_message :text
#  row_count     :integer
#  statement     :text
#  status        :string           not null
#  tool_name     :string           not null
#  created_at    :datetime         not null
#  api_token_id  :bigint
#  user_id       :bigint           not null
#
# Indexes
#
#  index_admin_mcp_audit_logs_on_api_token_id              (api_token_id)
#  index_admin_mcp_audit_logs_on_created_at                (created_at)
#  index_admin_mcp_audit_logs_on_tool_name_and_created_at  (tool_name,created_at)
#  index_admin_mcp_audit_logs_on_user_id                   (user_id)
#  index_admin_mcp_audit_logs_on_user_id_and_created_at    (user_id,created_at)
#
# Foreign Keys
#
#  fk_rails_...  (api_token_id => api_tokens.id)
#  fk_rails_...  (user_id => users.id)
#
class AdminMcpAuditLog < ApplicationRecord
  belongs_to :user
  belongs_to :api_token, optional: true

  validates :tool_name, presence: true
  validates :status, presence: true, inclusion: { in: %w[ok error] }

end
