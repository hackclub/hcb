# frozen_string_literal: true

require "rails_helper"

# The v3 API's single-record rules ask whether the record's org is
# transparent, not whether it's listed or in demo mode (only
# Api::V3::ActivityPolicy asks for a listed org). Donations also can't be
# pending. The rules about the org itself ask whether it's publicly visible.
RSpec.describe "v3 API policies on a transparent org" do
  records = {
    Api::V3::AchTransferPolicy       => ->(event) { AchTransfer.new(event:) },
    Api::V3::CheckDepositPolicy      => ->(event) { CheckDeposit.new(event:) },
    Api::V3::CheckPolicy             => ->(event) { Check.new.tap { it.association(:event).target = event } },
    Api::V3::DisbursementPolicy      => ->(event) { Disbursement.new(event:) },
    Api::V3::DonationPolicy          => ->(event) { Donation.new(event:, aasm_state: "deposited") },
    Api::V3::HcbFeePolicy            => ->(event) { BankFee.new(event:) },
    Api::V3::InvoicePolicy           => ->(event) { Invoice.new.tap { it.association(:event).target = event } },
    Api::V3::ReimbursedExpensePolicy => ->(event) { Reimbursement::ExpensePayout.new(event:) },
    Api::V3::StripeCardPolicy        => ->(event) { StripeCard.new(event:) },
    Api::V3::WirePolicy              => ->(event) { Wire.new(event:) },
    Api::V3::WiseTransferPolicy      => ->(event) { WiseTransfer.new(event:) },
  }.freeze

  orgs = {
    "listed"       => { is_indexable: true, demo_mode: false },
    "unlisted"     => { is_indexable: false, demo_mode: false },
    "in demo mode" => { is_indexable: true, demo_mode: true },
  }.freeze

  records.each do |policy, record|
    describe policy.name do
      orgs.each do |name, attributes|
        it "shows a record on a transparent org that's #{name}, to a signed-out visitor" do
          event = build_stubbed(:event, is_public: true, **attributes)

          expect(policy.new(record.call(event), user: nil).show?).to be(true)
        end
      end

      it "hides a record on a private org from a signed-out visitor" do
        event = build_stubbed(:event, is_public: false)

        expect(policy.new(record.call(event), user: nil).show?).to be(false)
      end
    end
  end

  describe Api::V3::EventPolicy do
    %i[show? transactions? donations? transfers? invoices? ach_transfers? checks? card_charges? cards?
       wire_transfers? wise_transfers? check_deposits? reimbursed_expenses? hcb_fees?].each do |rule|
      it "#{rule} follows Event#publicly_visible?, listed or not" do
        expect(described_class.new(build_stubbed(:event, is_public: true, is_indexable: false), user: nil).apply(rule)).to be(true)
        expect(described_class.new(build_stubbed(:event, is_public: false), user: nil).apply(rule)).to be(false)
        expect(described_class.new(build_stubbed(:event, :demo_mode, is_public: true), user: nil).apply(rule)).to be(false)
        expect(described_class.new(build_stubbed(:event, is_public: true, aasm_state: "unapproved"), user: nil).apply(rule)).to be(false)
      end
    end
  end
end
