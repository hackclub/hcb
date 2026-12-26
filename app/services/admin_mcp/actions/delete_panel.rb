# frozen_string_literal: true

module AdminMcp
  module Actions
    class DeletePanel < DashboardAction
      writes :dashboard_panels, :delete,
             about: "Take a panel off a dashboard.",
             example: "DELETE FROM dashboard_panels WHERE id = 8",
             required: %w[id],
             approval: APPROVAL

      def check! = panel

      def run!(_by)
        panel.destroy!
        { result: done(panel), changes: { "title" => [panel.title, nil] } }
      end

      def undo!(_by) = DashboardPanel.only_deleted.find_by(id: param(:id))&.recover
      def sentence = "Take “#{panel.title}” off the dashboard “#{dashboard_name}”"

      private

      def dashboard = @dashboard ||= panel.dashboard
      def panel = @panel ||= mine(DashboardPanel, :id, "dashboard panel")

    end
  end
end
