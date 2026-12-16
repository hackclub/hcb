# frozen_string_literal: true

require "rails_helper"

# Donations the equivalence spec doesn't build: ones whose org is gone.
# Event is soft-deleted, so `donation.event` is nil afterwards.
RSpec.describe DonationPolicy, type: :policy do
  legacy = PunditLegacy::DonationPolicy
  # Rules that read the org's settings raise on both sides without an org.
  org_rules = %i[start_donation? make_donation?]
  record = "a donation on a deleted org"

  let(:setup) do
    AuthzEquivalence::Setup.new(
      # The persona's own org, so a former member is asked too.
      records: lambda { |event, _user|
        event.destroy!
        { record => Donation.new(event_id: event.id) }
      },
      asks: { record => AuthzEquivalence.rules(legacy) - org_rules },
    )
  end

  it "builds a donation with no org" do
    donation = instance_exec(authz_org, nil, &setup.records).fetch(record)

    expect(donation.event_id).to be_present
    expect(donation.event).to be_nil
  end

  AuthorizationMatrix::PERSONAS.each do |persona|
    it "answers like Pundit for #{persona.to_s.tr("_", " ")} when the org was deleted" do
      differences = authz_equivalence_differences(legacy, described_class, persona:, setup:)

      expect(differences).to be_empty, AuthzEquivalence.report(differences)
    end
  end
end
