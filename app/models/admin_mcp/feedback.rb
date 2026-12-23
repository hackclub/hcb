# frozen_string_literal: true

# == Schema Information
#
# Table name: admin_mcp_feedback
#
#  id            :bigint           not null, primary key
#  needed        :text             not null
#  suggestion    :text
#  tried         :text
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  connection_id :bigint           not null
#
# Indexes
#
#  index_admin_mcp_feedback_on_connection_id  (connection_id)
#
# Foreign Keys
#
#  fk_rails_...  (connection_id => admin_mcp_connections.id)
#
module AdminMcp
  # Something an agent needed and couldn't get (L3), or a fix it suggests (L4).
  # Untrusted text: a person reads it before anything changes.
  class Feedback < ApplicationRecord
    self.table_name = "admin_mcp_feedback"

    belongs_to :connection, class_name: "AdminMcp::Connection"

  end
end
