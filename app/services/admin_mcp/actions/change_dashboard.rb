# frozen_string_literal: true

module AdminMcp
  module Actions
    class ChangeDashboard < DashboardAction
      writes :dashboards, :update,
             about: "Rename a dashboard or change its description.",
             example: "UPDATE dashboards SET name = 'Money in and out' WHERE id = 3",
             required: %w[id],
             optional: %w[name description],
             approval: APPROVAL

      def check!
        text(:name, max: 80, required: true) if params.key?("name")
        text(:description, max: 500)
        dashboard
      end

      def run!(_by) = { changes: change!(dashboard, values), result: done(dashboard) }
      def undo!(_by) = put_back!(dashboard)
      def sentence = "Change the dashboard “#{dashboard_name}”"
      def facts = values.map { |name, value| { label: name.humanize, value: value.presence || "Nothing" } }

      private

      def values = params.slice("name", "description").keys.index_with { |name| text(name) }

    end
  end
end
