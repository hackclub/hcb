# frozen_string_literal: true

module AdminMcp
  module Actions
    class SetRiskLevel < Base
      writes :organizations, :update,
             about: "Set how risky staff think an organization is: #{Event.risk_levels.keys.join(", ")}.",
             example: "UPDATE organizations SET risk_level = 'moderate' WHERE id = 12",
             required: %w[id risk_level],
             sets: { "risk_level" => :any },
             approval: "not needed: only staff see it, and it can be put back"

      def authorize!(user) = authorize_organization!(user, organization, :change_admin_settings?)
      def check! = Event.risk_levels.key?(level) || raise(Error, "risk_level must be one of #{Event.risk_levels.keys.join(", ")}.")
      def internal_and_reversible? = true

      def run!(_by)
        before = organization.risk_level
        organization.update!(risk_level: level)
        { changes: { "risk_level" => [before, level] } }
      end

      def reversible? = true

      def undo!(_by)
        raise Error, "Someone has changed the risk level since, so undoing would lose their change." if organization.reload.risk_level != level

        organization.update!(risk_level: action.changes_made["risk_level"].first)
      end

      def sentence = "Set #{organization_name(organization)}'s risk level to #{level}"
      def facts = [organization_fact("Organization", organization, :id), { label: "Risk level now", value: organization&.risk_level || "Not set" }]
      def organization_ids = [organization&.id]
      def record = organization
      def state = { "risk level" => organization&.risk_level }

      private

      def organization = @organization ||= find(Event, :id, "organization", table: "organizations")
      def level = text(:risk_level)

    end
  end
end
