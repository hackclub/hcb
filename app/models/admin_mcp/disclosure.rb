# frozen_string_literal: true

# == Schema Information
#
# Table name: admin_mcp_disclosures
#
#  id            :bigint           not null, primary key
#  column_name   :string           not null
#  expires_at    :datetime         not null
#  last_read_at  :datetime
#  read_count    :integer          default(0), not null
#  table_name    :string           not null
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  action_id     :bigint           not null
#  connection_id :bigint           not null
#  record_id     :bigint           not null
#
# Indexes
#
#  index_admin_mcp_disclosures_cell              (connection_id,table_name,record_id)
#  index_admin_mcp_disclosures_on_action_id      (action_id)
#  index_admin_mcp_disclosures_on_connection_id  (connection_id)
#
# Foreign Keys
#
#  fk_rails_...  (action_id => admin_mcp_actions.id)
#  fk_rails_...  (connection_id => admin_mcp_connections.id)
#
module AdminMcp
  # One sensitive cell a person agreed to share with one agent, for a while (R7).
  class Disclosure < ApplicationRecord
    TTL = 1.hour

    belongs_to :connection, class_name: "AdminMcp::Connection", inverse_of: :disclosures
    belongs_to :action, class_name: "AdminMcp::Action"

    scope :current, -> { where(expires_at: Time.current..) }

  end
end
