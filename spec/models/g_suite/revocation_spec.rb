# frozen_string_literal: true

require "rails_helper"

RSpec.describe GSuite::Revocation do
  around { |example| PublicActivity.with_tracking { example.run } }

  let(:g_suite) { create(:g_suite, domain: "example.org", aasm_state: "verified") }

  def scheduled = PublicActivity::Activity.where(key: "g_suite.revocation_scheduled")

  it "logs one ownerless row on the domain, with the reason" do
    GSuite::Revocation.create!(g_suite:, reason: :accounts_inactive)

    expect(scheduled.sole).to have_attributes(
      trackable: g_suite, owner: nil, event_id: g_suite.event_id,
      parameters: { domain: "example.org", reason: "accounts_inactive" }
    )
  end

  it "doesn't log when the revocation is resolved" do
    revocation = GSuite::Revocation.create!(g_suite:, reason: :invalid_dns)

    revocation.destroy!

    expect(PublicActivity::Activity.where(trackable: g_suite).pluck(:key)).to eq(["g_suite.revocation_scheduled"])
  end
end
