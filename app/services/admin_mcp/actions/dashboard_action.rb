# frozen_string_literal: true

module AdminMcp
  module Actions
    # What writes to dashboards share. A dashboard is only ever its person's, so
    # nothing on one leaves HCB and all of it can be put back.
    class DashboardAction < Base
      APPROVAL = "not needed: only your person can open it, and it can be undone"

      def authorize!(user) = user.id == connection.user_id || raise(Authz::Forbidden)
      def internal_and_reversible? = true
      def judged_by_earlier_steps? = false
      def reversible? = true

      def record = dashboard

      private

      def dashboard = @dashboard ||= mine(Dashboard, dashboard_param, "dashboard")
      def dashboard_param = :id
      def dashboard_name = dashboard&.name || "the new dashboard"

      # Any of the person's agents can look after their dashboards, so someone
      # who reconnects one keeps being able to change them.
      def mine(model, name, noun)
        return if pending_ref(name)

        id = param(name)
        found = model.find_by(id:) if id.to_s.match?(/\A\d+\z/)
        owner = found.is_a?(DashboardPanel) ? found.dashboard&.user_id : found&.user_id
        owner == connection.user_id ? found : raise(Error, "Your person has no #{noun} with id #{id.inspect}.")
      end

      # Updates, and keeps what was there so it can be put back.
      def change!(target, values)
        before = target.slice(*values.keys)
        target.update!(values)
        values.to_h { |name, value| [name, [before[name], value]] }
      end

      def put_back!(target)
        changed_since = action.changes_made.any? { |name, (_, after)| target[name] != after }
        raise Error, "It's been changed again since, so undoing would lose that." if changed_since

        target.update!(action.changes_made.transform_values(&:first))
      end

      def done(target, **result) = { id: target.id, url: dashboard.url, **result }.compact

    end
  end
end
