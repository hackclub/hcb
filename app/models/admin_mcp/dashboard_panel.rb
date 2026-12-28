# frozen_string_literal: true

# == Schema Information
#
# Table name: admin_mcp_dashboard_panels
#
#  id            :bigint           not null, primary key
#  deleted_at    :datetime
#  note          :text
#  position      :integer          not null
#  shows         :string           not null
#  sql           :text             not null
#  title         :string           not null
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  connection_id :bigint           not null
#  dashboard_id  :bigint           not null
#
# Indexes
#
#  index_admin_mcp_dashboard_panels_on_connection_id  (connection_id)
#  index_admin_mcp_dashboard_panels_on_dashboard_id   (dashboard_id)
#
# Foreign Keys
#
#  fk_rails_...  (connection_id => admin_mcp_connections.id)
#  fk_rails_...  (dashboard_id => admin_mcp_dashboards.id)
#
module AdminMcp
  # One SELECT on a dashboard. It holds the question, never the answer.
  class DashboardPanel < ApplicationRecord
    has_paper_trail
    acts_as_paranoid

    belongs_to :dashboard, class_name: "AdminMcp::Dashboard", inverse_of: :panels
    # Whichever agent wrote the SQL. The panel sees what that agent may see, so
    # its numbers are the ones the agent was describing in the title.
    belongs_to :connection, class_name: "AdminMcp::Connection"

    enum :shows, { number: "number", line: "line", bar: "bar", table: "table" }, prefix: true

    def data = PanelData.new(shows:, sql:, connection:)

  end
end
