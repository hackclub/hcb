# frozen_string_literal: true

require "rails_helper"

RSpec.describe Event::AffiliationPolicy, type: :policy do
  # Callers ask create? about the org or an application; the rest about an affiliation.
  on_affiliation = %i[update? destroy?]

  authz_equivalence(
    asks: {
      "the org"                       => %i[create?],
      "someone else's application"    => %i[create?],
      "an application without a user" => %i[create?],
      "on the org"                    => on_affiliation,
      "on someone else's application" => on_affiliation,
      "the persona's application"     => %i[create?],
      "on the persona's application"  => on_affiliation,
    },
  ) do |event, user|
    application = create(:event_application)
    records = {
      "the org"                       => event,
      "someone else's application"    => application,
      "an application without a user" => Event::Application.new,
      "on the org"                    => Event::Affiliation.new(affiliable: event),
      "on someone else's application" => Event::Affiliation.new(affiliable: application),
    }
    if user
      own = create(:event_application, user:)
      records["the persona's application"] = own
      records["on the persona's application"] = Event::Affiliation.new(affiliable: own)
    end
    records
  end
end
