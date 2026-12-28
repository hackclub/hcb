# frozen_string_literal: true

module AdminMcp
  module Actions
    class FreezeOrganization < Base
      writes :organizations, :update,
             about: "Stop an organization moving money, or let it again.",
             example: "UPDATE organizations SET is_frozen = true WHERE id = 12",
             required: %w[id is_frozen],
             sets: { "is_frozen" => :any }

      def authorize!(user) = authorize_organization!(user, organization, :change_admin_settings?)

      def run!(_by)
        before = organization.financially_frozen?
        organization.update!(financially_frozen: freeze?)
        { result: { "id" => organization.id }, changes: { "is_frozen" => [before, freeze?] } }
      end

      def sentence = "#{freeze? ? "Freeze" : "Unfreeze"} #{organization_name(organization)}"
      def facts = [organization_fact("Organization", organization, :id), ({ label: "It has", value: money(organization.balance_available_v2_cents) } if organization), ({ label: "Now", value: organization.financially_frozen? ? "Frozen" : "Not frozen" } if organization)].compact
      def risks = [freeze? ? "Its cards and transfers stop working" : "It'll be able to spend and send money", ("It hasn't signed a contract yet" if organization.nil? && !freeze?)].compact
      def high_stakes? = !freeze?
      def organization_ids = [organization&.id]
      def related_records = [organization].compact
      def record = organization
      def state = organization ? { "frozen" => organization.financially_frozen? } : {}

      private

      def organization = @organization ||= find(Event, :id, "organization", table: "organizations")
      def freeze? = truthy?(:is_frozen)

    end
  end
end
