# frozen_string_literal: true

module AdminMcp
  module Actions
    class ChangePanel < AddPanel
      writes :dashboard_panels, :update,
             about: "Change a panel: its title, note, sql, how it's shown or its position (lowest first).",
             example: "UPDATE dashboard_panels SET title = 'Raised each week', shows = 'bar' WHERE id = 8",
             required: %w[id],
             optional: FIELDS,
             approval: APPROVAL

      def check!
        values
        check_panel!(shows: values["shows"] || panel.shows, sql: values["sql"] || panel.sql) if values.key?("sql") || values.key?("shows")
        panel
      end

      # The panel now runs with this agent's settings if it wrote the query.
      def run!(_by)
        changes = change!(panel, values.key?("sql") ? values.merge("connection_id" => connection.id) : values)
        { changes:, result: done(panel, note: note_for_agent) }
      end

      def undo!(_by) = put_back!(panel)
      def sentence = "Change “#{panel.title}” on the dashboard “#{dashboard_name}”"

      private

      def dashboard = panel&.dashboard
      def panel = @panel ||= mine(DashboardPanel, :id, "dashboard panel")

    end
  end
end
