# frozen_string_literal: true

require "rails_helper"

RSpec.describe Metric::User::ReimbursementAmount do
  let_it_be(:user) { create(:user) }

  # A paid report in `currency`, and the US dollars that left the organization
  # for it. Payout holdings are inserted directly, since creating one for real
  # runs the whole payout flow.
  def paid_report(currency:, usd_cents:, reimbursed_at: Time.zone.local(Metric.year, 6, 3))
    create(:reimbursement_report, user:).tap do |report|
      report.update_columns(aasm_state: :reimbursed, currency:, submitted_at: reimbursed_at - 2.days, reimbursed_at:)
      row = {
        reimbursement_reports_id: report.id, amount_cents: usd_cents, aasm_state: "settled",
        created_at: reimbursed_at, updated_at: reimbursed_at
      }
      Reimbursement::PayoutHolding.insert!(row)
    end
  end

  def amount = described_class.new(subject: user).calculate

  it "adds up reports paid in other currencies in US dollars" do
    # 13,906,400 rupiah used to be added up as $139,064.
    paid_report(currency: "IDR", usd_cents: 78_672)
    paid_report(currency: "EUR", usd_cents: 11_650)

    expect(amount).to eq(90_322)
  end

  it "adds up dollar reports as before" do
    paid_report(currency: "USD", usd_cents: 4_200)
    paid_report(currency: "USD", usd_cents: 800)

    expect(amount).to eq(5_000)
  end

  it "only counts reports paid this year" do
    paid_report(currency: "USD", usd_cents: 4_200)
    paid_report(currency: "USD", usd_cents: 9_999, reimbursed_at: Time.zone.local(Metric.year - 1, 12, 30))

    expect(amount).to eq(4_200)
  end
end
