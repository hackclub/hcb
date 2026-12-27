# frozen_string_literal: true

require "rails_helper"

RSpec.describe Metric::User::ContractorEarnings do
  let_it_be(:user) { create(:user) }
  let_it_be(:legal_entity) { create(:legal_entity_user, user:).legal_entity }

  # `attempt` is the state of the payment's transfer. A sent payment only
  # counts while its transfer is still in flight.
  def payment(event:, amount_cents:, state: :successful, at: Time.zone.local(Metric.year, 6, 1), settled_at: at, attempt: :sent)
    payee = Payee.find_by(event:, legal_entity:) || create(:payee, event:, legal_entity:)
    create(:payment, payee:, amount_cents:).tap do |p|
      p.update_columns(aasm_state: state, sent_at: at, successful_at: (settled_at if state == :successful))
      create(:payment_attempt, attempt, payment: p) if attempt
    end
  end

  it "totals this year's payments per organization, with the contractor's roles" do
    design = create(:event, name: "Orpheus Hacks")
    robotics = create(:event, name: "Team 1234")
    position = create(:payroll_position, payee: create(:payee, event: design, legal_entity:), title: "Lead Designer", aasm_state: :onboarded)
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

  it "ignores payments whose transfer bounced, or that were canceled" do
    event = create(:event)
    payment(event:, amount_cents: 10_000, state: :sent, attempt: :failed)
    payment(event:, amount_cents: 10_000, state: :canceled, attempt: nil)

    expect(described_class.new(subject: user).calculate).to eq(amount: 0, paymentCount: 0, organizations: [])
  end

  # Counting by when a payment was sent keeps it in the same year once it settles.
  it "counts a payment in the year it was sent, even if it settled the next year" do
    event = create(:event, name: "Orpheus Hacks")
    payment(event:, amount_cents: 10_000, at: Time.zone.local(Metric.year, 12, 30), settled_at: Time.zone.local(Metric.year + 1, 1, 2))
    payment(event:, amount_cents: 99_000, at: Time.zone.local(Metric.year - 1, 12, 30), settled_at: Time.zone.local(Metric.year, 1, 2))

    expect(described_class.new(subject: user).calculate[:amount]).to eq(10_000)
  end
end
