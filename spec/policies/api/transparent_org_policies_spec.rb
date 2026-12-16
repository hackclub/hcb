# frozen_string_literal: true

require "rails_helper"

# As the Pundit policies did, the v3 API's single-record rules ask whether the
# record's org is transparent, not whether it's listed or in demo mode (only
# Api::ActivityPolicy asks for a listed org). Donations also can't be pending.
RSpec.describe "v3 API policies on a transparent org" do
  records = {
    Api::AchTransferPolicy       => ->(event) { AchTransfer.new(event:) },
    Api::CheckDepositPolicy      => ->(event) { CheckDeposit.new(event:) },
    Api::CheckPolicy             => ->(event) { Check.new.tap { it.association(:event).target = event } },
    Api::DisbursementPolicy      => ->(event) { Disbursement.new(event:) },
    Api::DonationPolicy          => ->(event) { Donation.new(event:, aasm_state: "deposited") },
    Api::HcbFeePolicy            => ->(event) { BankFee.new(event:) },
    Api::InvoicePolicy           => ->(event) { Invoice.new.tap { it.association(:event).target = event } },
    Api::ReimbursedExpensePolicy => ->(event) { Reimbursement::ExpensePayout.new(event:) },
    Api::StripeCardPolicy        => ->(event) { StripeCard.new(event:) },
    Api::WirePolicy              => ->(event) { Wire.new(event:) },
    Api::WiseTransferPolicy      => ->(event) { WiseTransfer.new(event:) },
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

          expect(policy.new(nil, record.call(event)).show?).to be(true)
        end
      end

      it "hides a record on a private org from a signed-out visitor" do
        event = build_stubbed(:event, is_public: false)

        expect(policy.new(nil, record.call(event)).show?).to be(false)
      end
    end
  end

  describe Api::EventPolicy do
    %i[show? transactions? donations? transfers? invoices? ach_transfers? checks? card_charges? cards?
       wire_transfers? wise_transfers? check_deposits? reimbursed_expenses? hcb_fees?].each do |rule|
      it "#{rule} follows transparency alone" do
        expect(described_class.new(nil, build_stubbed(:event, :demo_mode, is_public: true, is_indexable: false)).public_send(rule)).to be(true)
        expect(described_class.new(nil, build_stubbed(:event, is_public: false)).public_send(rule)).to be(false)
      end
    end
  end
end
