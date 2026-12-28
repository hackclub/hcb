# frozen_string_literal: true

module AdminMcp
  module Actions
    class CreateOrganization < Base
      writes :organizations, :insert,
             about: "Create an organization. It starts frozen and with nobody on it. Add RETURNING id AS new_org and later statements can use ref('new_org').",
             example: "INSERT INTO organizations (name, country, is_transparent) VALUES ('Lake City Robotics', 'US', false) RETURNING id AS new_org",
             required: %w[name],
             optional: %w[country is_transparent plan risk_level mission]

      PLANS = -> { Event::Plan.available_plans.map { |plan| plan.name.demodulize } }

      def authorize!(user) = authz(user).authorize!(Event, to: :create?)

      def check!
        text(:name, required: true)
        raise Error, "country must be a two-letter code, like US." if country && !Event.countries.key?(country)
        raise Error, "plan must be one of #{PLANS.call.join(", ")}." if param(:plan) && PLANS.call.exclude?(param(:plan))
        raise Error, "risk_level must be one of #{Event.risk_levels.keys.join(", ")}." if param(:risk_level) && !Event.risk_levels.key?(param(:risk_level))
      end

      def run!(_by)
        event = EventService::Create.new(
          name: text(:name), country: country || "US", point_of_contact_id: connection.user_id, approved: true,
          is_public: truthy?(:is_transparent), plan: "Event::Plan::#{param(:plan) || "Standard"}", risk_level: param(:risk_level)
        ).run
        event.update!(description: text(:mission)) if text(:mission)
        { result: { "id" => event.id, "slug" => event.slug, "url" => urls.event_url(event) }, changes: { "organization" => [nil, event.id] } }
      end

      def sentence = "Create an organization called #{text(:name)}"

      def facts
        similar = Event.where("lower(name) = lower(?)", text(:name)).first
        [
          { label: "Name", value: text(:name), user_written: true },
          { label: "Country", value: country || "US" },
          { label: "Plan", value: param(:plan) || "Standard" },
          { label: "Its ledger is", value: truthy?(:is_transparent) ? "Public" : "Private" },
          { label: "Point of contact", value: connection.user.name },
          { label: "Starts", value: "Frozen, with nobody on it" },
          ({ label: "Already on HCB", value: similar.name, url: urls.event_url(similar), detail: "An organization with the same name" } if similar),
        ].compact
      end

      def risks
        [("There's already an organization called #{text(:name)}" if Event.exists?(["lower(name) = lower(?)", text(:name)])), ("Its ledger will be public" if truthy?(:is_transparent))].compact
      end

      # Brand new, so it can't be one the agent was limited to.
      def outside_limits? = connection.limits.present?
      def record = Event.find_by(id: action.result["id"])

      private

      def country = param(:country).presence

    end
  end
end
