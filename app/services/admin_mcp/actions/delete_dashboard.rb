# frozen_string_literal: true

module AdminMcp
  module Actions
    class DeleteDashboard < DashboardAction
      writes :dashboards, :delete,
             about: "Delete a dashboard and everything on it.",
             example: "DELETE FROM dashboards WHERE id = 3",
             required: %w[id],
             approval: APPROVAL

      def check! = dashboard

      def run!(_by)
        result = done(dashboard).except(:url)
        dashboard.destroy!
        { result:, changes: { "name" => [dashboard.name, nil] } }
      end

      def undo!(_by) = Dashboard.only_deleted.find_by(id: param(:id))&.recover
      def sentence = "Delete the dashboard “#{dashboard_name}”"

    end
  end
end
