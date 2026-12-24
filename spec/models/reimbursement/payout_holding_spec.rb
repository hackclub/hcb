# frozen_string_literal: true

require "rails_helper"

RSpec.describe Reimbursement::PayoutHolding, type: :model do
  before { create(:event, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING) }

  let(:report) { create(:reimbursement_report) }
  let(:payout_holding) { described_class.create!(report:, amount_cents: 130_00, aasm_state: :sent) }

  describe "#mark_sent" do
    let_it_be(:user) { create(:user) }
    let_it_be(:event) { create(:event) }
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
