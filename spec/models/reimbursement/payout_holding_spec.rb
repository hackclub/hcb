# frozen_string_literal: true

require "rails_helper"

RSpec.describe Reimbursement::PayoutHolding, type: :model do
  before { create(:event, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING) }

  let(:report) { create(:reimbursement_report) }
  let(:payout_holding) { described_class.create!(report:, amount_cents: 130_00, aasm_state: :sent) }

  describe "#mark_sent" do
    let(:user) { create(:user) }
    let(:event) { create(:event) }
    let(:report) { create(:reimbursement_report, user:, event:, aasm_state: :reimbursed) }
    let(:payout_holding) { described_class.create!(report:, amount_cents: 130_00, aasm_state: :settled) }

    def reimbursed_activities
      PublicActivity::Activity.where(trackable: report, key: "reimbursement_report.reimbursed")
    end

    it "logs the report as reimbursed in the submitter's feed and the report's organization" do
      PublicActivity.with_tracking { payout_holding.mark_sent! }

      expect(reimbursed_activities.sole).to have_attributes(owner: user, recipient: user, event_id: event.id)
    end

    it "logs it again when a failed payout is sent again" do
      PublicActivity.with_tracking do
        payout_holding.mark_sent!
        payout_holding.update_columns(aasm_state: "failed")
        payout_holding.mark_settled!
        payout_holding.mark_sent!
      end

      expect(reimbursed_activities.count).to eq(2)
    end
  end

  describe ".failed_non_wise" do
    before do
      stub_request(:get, /api\.column\.com\/institutions/) # the wire factory's recipient bank is German
        .to_return(status: 200, body: { country_code: "DE" }.to_json, headers: { "Content-Type" => "application/json" })
    end

    def wire
      create(:wire, event: create(:event, :with_positive_balance))
    end

    it "returns failed payouts that did not go out through Wise" do
      user = create(:user)
      wise_transfer = WiseTransfer.create!(
        event: create(:event), user:, amount_cents: 10_00, currency: "CAD", recipient_country: "CA",
        address_postal_code: "M5V2T6", recipient_name: "Fiona Hackworth", recipient_email: "fiona@example.com",
        payment_for: "Reimbursement", recipient_birthday: "01/15/1990", quoted_usd_amount_cents: 7_50 # skips generate_quote!, which needs a live exchange rate
      )
      failed_wire = described_class.create!(report: create(:reimbursement_report), amount_cents: 10_00, aasm_state: :failed, wire:)
      described_class.create!(report: create(:reimbursement_report), amount_cents: 10_00, aasm_state: :failed, wise_transfer:)
      described_class.create!(report: create(:reimbursement_report), amount_cents: 10_00, aasm_state: :sent, wire:)

      expect(described_class.failed_non_wise).to contain_exactly(failed_wire)
    end
  end

  describe "#cancel_failed_payout" do
    let!(:system_user) { create(:user, id: User::SYSTEM_USER_ID) }
    let(:event) { create(:event) }
    let(:report) { create(:reimbursement_report, event:) }
    let(:payout_holding) { described_class.create!(report:, amount_cents: 130_00, aasm_state: :failed) }

    # A settled expense payout: its money has moved, so reversing it sends a book transfer back.
    let!(:expense_payout) do
      expense = create(:reimbursement_expense, report:, memo: "Test expense")
      expense.update_column(:aasm_state, "approved")
      report.update_column(:aasm_state, "reimbursement_approved")

      Reimbursement::ExpensePayout.create!(amount_cents: -expense.amount_cents, event:, expense:).tap do |payout|
        payout.update_columns(aasm_state: "settled", reimbursement_payout_holdings_id: payout_holding.id)
      end
    end

    before do
      report.update_column(:aasm_state, "reimbursed")
      allow(ColumnService).to receive(:post)
    end

    it "reverses the holding, its expense payouts and the report" do
      expect(payout_holding.cancel_failed_payout).to be(true)

      expect(payout_holding.reload).to be_reversed
      expect(expense_payout.reload).to be_reversed
      expect(report.reload).to be_reversed
      expect(report.comments).to be_empty
    end

    it "leaves everything as it was when a guard refuses the reversal" do
      report.update_column(:aasm_state, "reimbursement_approved")

      expect(payout_holding.cancel_failed_payout).to be(false)

      expect(ColumnService).not_to have_received(:post)
      expect(payout_holding.reload).to be_failed
      expect(report.comments).to be_empty
    end

    it "leaves the holding failed, to be tried again, when its own book transfer fails" do
      allow(ColumnService).to receive(:post).and_raise("Column is down")
      expect(Rails.error).to receive(:report).with(an_instance_of(RuntimeError), a_hash_including(severity: :warning, context: a_hash_including(half_reversed: false)))

      expect(payout_holding.cancel_failed_payout).to be(false)

      expect(payout_holding.reload).to be_failed
      expect(expense_payout.reload).to be_settled
      expect(report.comments).to be_empty
    end

    it "tells ops when it stops after reversing the holding, since nothing retries it" do
      calls = 0
      allow(ColumnService).to receive(:post) { raise "Column is down" if (calls += 1) > 1 }
      expect(Rails.error).to receive(:report).with(an_instance_of(RuntimeError), a_hash_including(severity: :error, context: a_hash_including(half_reversed: true)))

      expect(payout_holding.cancel_failed_payout).to be(false)

      expect(payout_holding.reload).to be_reversed
      expect(expense_payout.reload).to be_settled
      expect(report.reload).to be_reimbursed

      note = report.comments.sole
      expect(note).to be_admin_only
      expect(note.user).to eq(system_user)
      expect(note.content).to include("RuntimeError: Column is down")
      expect(note.content).to include("1 of 1 expense payouts still need reversing and the report still needs marking as reversed")
    end

    it "tells ops when only marking the report reversed fails" do
      allow_any_instance_of(Reimbursement::Report).to receive(:mark_reversed!).and_raise("boom")

      expect(payout_holding.cancel_failed_payout).to be(false)

      expect(expense_payout.reload).to be_reversed
      expect(report.comments.sole.content).to include("was reversed, but the report still needs marking as reversed.")
    end
  end

  describe "#mark_failed", versioning: true do
    it "schedules a reminder after 3, 7, and 14 days tied to this failure" do
      freeze_time do
        payout_holding.mark_failed!
        failure_id = payout_holding.current_failure_id

        Reimbursement::PayoutHolding::REMINDER_DAYS.each do |days|
          expect(Reimbursement::FailedPayoutReminderJob).to have_been_enqueued.with(payout_holding, days, failure_id).at(days.days.from_now)
        end
      end
    end
  end
end
