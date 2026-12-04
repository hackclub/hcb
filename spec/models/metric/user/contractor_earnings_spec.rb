# frozen_string_literal: true

require "rails_helper"

RSpec.describe Metric::User::ContractorEarnings do
  let(:user) { create(:user) }
  let(:legal_entity) { create(:legal_entity_user, user:).legal_entity }

  def payment(event:, amount_cents:, state: :successful, at: Time.zone.local(Metric.year, 6, 1), currency: "USD")
    payee = Payee.find_by(event:, legal_entity:) || create(:payee, event:, legal_entity:)
    create(:payment, payee:, amount_cents:, currency:).tap do |p|
      p.update_columns(aasm_state: state, sent_at: at, successful_at: (at if state == :successful))
    end
  end

  it "totals this year's payments per organization, with the contractor's roles" do
    design = create(:event, name: "Orpheus Hacks")
    robotics = create(:event, name: "Team 1234")
    position = create(:payroll_position, payee: create(:payee, event: design, legal_entity:), title: "Lead Designer")
    first = payment(event: design, amount_cents: 30_000)
    position.invoices.create!(name: "June", amount_cents: 30_000, start_date: position.start_date, end_date: position.start_date, payment: first)
    payment(event: design, amount_cents: 20_000, state: :sent)
    payment(event: robotics, amount_cents: 10_000)

    expect(described_class.new(subject: user).calculate).to eq(
      amount: 60_000,
      paymentCount: 3,
      organizations: [
        { name: "Orpheus Hacks", amount: 50_000, roles: ["Lead Designer"] },
        { name: "Team 1234", amount: 10_000, roles: [] },
      ]
    )
  end

  it "ignores payments from other years and ones that never went out" do
    event = create(:event)
    payment(event:, amount_cents: 10_000, at: Time.zone.local(Metric.year - 1, 12, 31))
    payment(event:, amount_cents: 10_000, state: :rejected)

    expect(described_class.new(subject: user).calculate).to eq(amount: 0, paymentCount: 0, organizations: [])
  end
end
