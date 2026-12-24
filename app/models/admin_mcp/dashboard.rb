# frozen_string_literal: true

# == Schema Information
#
# Table name: admin_mcp_dashboards
#
#  id            :bigint           not null, primary key
#  deleted_at    :datetime
#  description   :text
#  name          :string           not null
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  connection_id :bigint           not null
#  user_id       :bigint           not null
#
# Indexes
#
#  index_admin_mcp_dashboards_on_connection_id  (connection_id)
#  index_admin_mcp_dashboards_on_user_id        (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (connection_id => admin_mcp_connections.id)
#  fk_rails_...  (user_id => users.id)
#
module AdminMcp
  # A page of live HCB data an agent put together for its person (R5). Only that
  # person can open it, and it stays theirs if the agent is disconnected.
  class Dashboard < ApplicationRecord
    MAX_PANELS = 12

    has_paper_trail
    acts_as_paranoid

    belongs_to :user
    belongs_to :connection, class_name: "AdminMcp::Connection"
    has_many :panels, -> { order(:position, :id) }, class_name: "AdminMcp::DashboardPanel", inverse_of: :dashboard

    def url = Rails.application.routes.url_helpers.admin_mcp_dashboard_url(self)

  end
end
