# frozen_string_literal: true

require "rails_helper"

RSpec.describe Metric::User::ReimbursementCount do
  let_it_be(:user) { create(:user) }

  def report(aasm_state:, submitted_at:, reimbursed_at: nil)
    create(:reimbursement_report, user:).tap do |report|
      report.update_columns(aasm_state:, submitted_at:, reimbursed_at:)
    end
  end

  # The slide shows this next to ReimbursementAmount, which sums reports paid
  # this year, so both have to count the same reports.
  it "counts the reports reimbursed this year, matching ReimbursementAmount" do
    report(aasm_state: :reimbursed, submitted_at: Time.zone.local(Metric.year - 1, 12, 20), reimbursed_at: Time.zone.local(Metric.year, 1, 5))
    report(aasm_state: :reimbursed, submitted_at: Time.zone.local(Metric.year, 6, 1), reimbursed_at: Time.zone.local(Metric.year, 6, 3))

    expect(described_class.new(subject: user).calculate).to eq(2)
  end

  it "ignores reports that weren't paid this year" do
    report(aasm_state: :reimbursed, submitted_at: Time.zone.local(Metric.year - 1, 3, 1), reimbursed_at: Time.zone.local(Metric.year - 1, 3, 5))
    report(aasm_state: :reimbursement_approved, submitted_at: Time.zone.local(Metric.year, 6, 1))
    report(aasm_state: :submitted, submitted_at: Time.zone.local(Metric.year, 7, 1))

    expect(described_class.new(subject: user).calculate).to eq(0)
  end
end
