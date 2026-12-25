# frozen_string_literal: true

# == Schema Information
#
# Table name: admin_mcp_tool_call_logs
#
#  id                 :bigint           not null, primary key
#  arguments_redacted :jsonb            not null
#  duration_ms        :integer
#  error_code         :string
#  intent             :text
#  metadata           :jsonb            not null
#  status             :string           default("ok"), not null
#  tool_name          :string           not null
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  connection_id      :bigint           not null
#  sequence_id        :string
#  user_id            :bigint           not null
#
# Indexes
#
#  index_admin_mcp_tool_call_logs_on_connection_id  (connection_id)
#  index_admin_mcp_tool_call_logs_on_user_id        (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (connection_id => admin_mcp_connections.id)
#  fk_rails_...  (user_id => users.id)
#
module AdminMcp
  class ToolCallLog < ApplicationRecord
    belongs_to :connection, inverse_of: :tool_call_logs
    belongs_to :user

    enum :status, { ok: "ok", error: "error" }, validate: true

    validates :tool_name, presence: true

  end
end
