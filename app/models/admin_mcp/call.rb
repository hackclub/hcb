# frozen_string_literal: true

# == Schema Information
#
# Table name: admin_mcp_calls
#
#  id            :bigint           not null, primary key
#  duration_ms   :integer
#  error         :text
#  goal          :text
#  mode          :string           not null
#  row_count     :integer
#  sql           :text
#  tables        :jsonb            not null
#  tool          :string           not null
#  truncated     :boolean          default(FALSE), not null
#  created_at    :datetime         not null
#  connection_id :bigint           not null
#
# Indexes
#
#  index_admin_mcp_calls_on_connection_id  (connection_id)
#  index_admin_mcp_calls_on_created_at     (created_at)
#
# Foreign Keys
#
#  fk_rails_...  (connection_id => admin_mcp_connections.id)
#
module AdminMcp
  # One tool call (L1). Never holds results, only what was asked.
  class Call < ApplicationRecord
    belongs_to :connection, class_name: "AdminMcp::Connection", inverse_of: :calls

  end
end
