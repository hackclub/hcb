# frozen_string_literal: true

module AdminMcp
  module Actions
    class CreateDashboard < DashboardAction
      writes :dashboards, :insert,
             about: "Make your person a page in HCB that updates itself every minute while they have it open. Only they can open it. It's empty until you add dashboard_panels, which you can do in the same submit.",
             example: "INSERT INTO dashboards (name) VALUES ('Money in') RETURNING id AS board; INSERT INTO dashboard_panels (dashboard_id, title, shows, sql) VALUES (ref('board'), 'Raised each month', 'line', $$SELECT date_trunc('month', date) AS month, sum(amount_cents) AS raised_cents FROM transactions WHERE type IN ('donation', 'invoice') AND date > now() - interval '1 year' GROUP BY 1 ORDER BY 1$$)",
             required: %w[name],
             optional: %w[description],
             approval: APPROVAL

      def check!
        text(:name, max: 80, required: true)
        text(:description, max: 500)
      end

      def run!(_by)
        @dashboard = Dashboard.create!(user: connection.user, connection:, name: text(:name), description: text(:description))
        { result: done(@dashboard), changes: { "name" => [nil, @dashboard.name] } }
      end

      def undo!(_by) = dashboard&.destroy!

      def sentence = "Make the dashboard “#{text(:name)}”"
      def record = (dashboard if action.result["id"])

      private

      def dashboard = @dashboard ||= Dashboard.find_by(id: action.result["id"])

    end
  end
end
