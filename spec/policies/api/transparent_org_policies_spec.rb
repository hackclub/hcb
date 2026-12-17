# frozen_string_literal: true

require "rails_helper"

# As the Pundit policies did, the v3 API's single-record rules ask whether the
# record's org is transparent, not whether it's listed or in demo mode (only
# Authz::Api::ActivityPolicy asks for a listed org). Donations also can't be pending.
RSpec.describe "v3 API policies on a transparent org" do
  records = {
    Authz::Api::AchTransferPolicy       => ->(event) { AchTransfer.new(event:) },
    Authz::Api::CheckDepositPolicy      => ->(event) { CheckDeposit.new(event:) },
    Authz::Api::CheckPolicy             => ->(event) { Check.new.tap { it.association(:event).target = event } },
    Authz::Api::DisbursementPolicy      => ->(event) { Disbursement.new(event:) },
    Authz::Api::DonationPolicy          => ->(event) { Donation.new(event:, aasm_state: "deposited") },
    Authz::Api::HcbFeePolicy            => ->(event) { BankFee.new(event:) },
    Authz::Api::InvoicePolicy           => ->(event) { Invoice.new.tap { it.association(:event).target = event } },
    Authz::Api::ReimbursedExpensePolicy => ->(event) { Reimbursement::ExpensePayout.new(event:) },
    Authz::Api::StripeCardPolicy        => ->(event) { StripeCard.new(event:) },
    Authz::Api::WirePolicy              => ->(event) { Wire.new(event:) },
    Authz::Api::WiseTransferPolicy      => ->(event) { WiseTransfer.new(event:) },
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

  describe Authz::Api::EventPolicy do
    %i[show? transactions? donations? transfers? invoices? ach_transfers? checks? card_charges? cards?
       wire_transfers? wise_transfers? check_deposits? reimbursed_expenses? hcb_fees?].each do |rule|
      it "#{rule} follows transparency alone" do
        expect(described_class.new(build_stubbed(:event, :demo_mode, is_public: true, is_indexable: false), user: nil).apply(rule)).to be(true)
        expect(described_class.new(build_stubbed(:event, is_public: false), user: nil).apply(rule)).to be(false)
      end
    end
  end
end
