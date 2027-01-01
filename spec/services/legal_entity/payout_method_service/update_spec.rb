# frozen_string_literal: true

require "rails_helper"

RSpec.describe LegalEntity::PayoutMethodService::Update do
  let_it_be(:user) { create(:user) }

  def valid_ach_attrs
    { account_number: "12345678", routing_number: "021000021" }
  end

  def valid_wise_attrs
    {
      address_line1: "1 Main St", address_city: "Toronto", address_state: "ON",
      address_postal_code: "M5V2T6", recipient_country: "CA", currency: "CAD",
      recipient_birthday: "01/15/1990"
    }
  end

  def seed_default(details)
    user.personal_legal_entity.payout_methods.create!(default: true, details:)
  end

  describe "#run" do
    before do
      stub_request(:get, /api\.column\.com\/institutions/)
        .to_return(status: 200, body: { country_code: "GB" }.to_json, headers: { "Content-Type" => "application/json" })
    end

    it "creates the chosen method as the user's default when none exists" do
      service = described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "LegalEntity::PayoutMethod::AchTransfer",
        details_attrs: valid_ach_attrs
      )

      expect(service.run).to be(true)

      default = user.reload.default_payout_method
      expect(default).to be_present
      expect(default).to be_default
      expect(default.details).to be_a(LegalEntity::PayoutMethod::AchTransfer)
      expect(default.details.routing_number).to eq("021000021")
    end

    it "stores a trimmed user-provided name and ignores a blank one" do
      named = described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "LegalEntity::PayoutMethod::AchTransfer",
        details_attrs: valid_ach_attrs,
        name: "  My Chase Bank Account  "
      )
      expect(named.run).to be(true)
      expect(named.payout_method.name).to eq("My Chase Bank Account")

      unnamed = described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "LegalEntity::PayoutMethod::AchTransfer",
        details_attrs: valid_ach_attrs,
        name: "   "
      )
      expect(unnamed.run).to be(true)
      expect(unnamed.payout_method.name).to be_nil
    end

    it "keeps the existing ACH numbers when they come back masked (e.g. a nickname-only edit)" do
      existing = seed_default(LegalEntity::PayoutMethod::AchTransfer.new(valid_ach_attrs))

      service = described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "LegalEntity::PayoutMethod::AchTransfer",
        details_attrs: { account_number: "••••5678", routing_number: "•••••0021" },
        name: "My Chase Bank Account",
        replacing: existing
      )

      expect(service.run).to be(true)
      expect(service.payout_method.name).to eq("My Chase Bank Account")
      expect(service.payout_method.details.account_number).to eq("12345678")
      expect(service.payout_method.details.routing_number).to eq("021000021")
    end

    it "updates the ACH numbers when the user actually re-enters them" do
      existing = seed_default(LegalEntity::PayoutMethod::AchTransfer.new(valid_ach_attrs))

      service = described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "LegalEntity::PayoutMethod::AchTransfer",
        details_attrs: { account_number: "87654321", routing_number: "021000021" },
        replacing: existing
      )

      expect(service.run).to be(true)
      expect(service.payout_method.details.account_number).to eq("87654321")
    end

    it "replaces the existing default and unsets the previous one" do
      old = seed_default(LegalEntity::PayoutMethod::Check.new(
                           address_line1: "1 Main St", address_city: "New York",
                           address_state: "NY", address_postal_code: "10001"
                         ))

      service = described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "LegalEntity::PayoutMethod::AchTransfer",
        details_attrs: valid_ach_attrs
      )

      expect(service.run).to be(true)
      expect(user.personal_legal_entity.payout_methods.where(default: true).count).to eq(1)
      expect(user.reload.default_payout_method.details).to be_a(LegalEntity::PayoutMethod::AchTransfer)
      expect(old.reload).not_to be_default
    end

    it "fails without persisting when the type is not a supported payout method" do
      service = described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "User::PayoutMethod::AchTransfer",
        details_attrs: valid_ach_attrs
      )

      expect(service.run).to be(false)
      expect(service.error_messages).to be_present
      expect(user.reload.default_payout_method).to be_nil
    end

    it "does not instantiate an arbitrary class named by the type" do
      # Guards against code injection: a real but non-allowlisted class must be
      # rejected by name without being resolved or instantiated.
      user # create before spying (FactoryBot legitimately calls User.new)
      allow(User).to receive(:new).and_call_original

      service = described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "User",
        details_attrs: valid_ach_attrs
      )

      expect(service.run).to be(false)
      expect(user.reload.default_payout_method).to be_nil
      expect(User).not_to have_received(:new)
    end

    it "surfaces detail validation errors without persisting" do
      service = described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "LegalEntity::PayoutMethod::AchTransfer",
        details_attrs: { account_number: "12345678", routing_number: "nope" }
      )

      expect(service.run).to be(false)
      expect(service.error_messages.join(" ")).to match(/routing number/i)
      expect(user.reload.default_payout_method).to be_nil
    end

    it "allows switching to Wise" do
      seed_default(LegalEntity::PayoutMethod::AchTransfer.new(valid_ach_attrs))
      report = create(:reimbursement_report, user:, event: create(:event), aasm_state: :reimbursement_requested)
      expect(report.legal_entity_payout_method).to be_present

      service = described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "LegalEntity::PayoutMethod::WiseTransfer",
        details_attrs: valid_wise_attrs
      )

      expect(service.run).to be(true)
      expect(user.reload.default_payout_method.details).to be_a(LegalEntity::PayoutMethod::WiseTransfer)
    end

    def failed_payout_holding_for(report, **transfer)
      Reimbursement::PayoutHolding.create!(report:, amount_cents: 10_00, aasm_state: :settled, **transfer).tap do |payout_holding|
        payout_holding.mark_sent!
        payout_holding.mark_failed!
      end
    end

    it "refuses to switch to Wise while a payout that failed on another rail is outstanding" do
      create(:event, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING)
      old_pm = seed_default(LegalEntity::PayoutMethod::Wire.new(account_number: "GB29NWBK60161331926819", bic_code: "NWBKGB2L", recipient_country: 1))
      report = create(:reimbursement_report, user:, event: create(:event), aasm_state: :reimbursed, name: "Train tickets")
      stub_request(:get, /api\.column\.com\/institutions/) # the wire factory's recipient bank is German
        .to_return(status: 200, body: { country_code: "DE" }.to_json, headers: { "Content-Type" => "application/json" })
      payout_holding = failed_payout_holding_for(report, wire: create(:wire, event: create(:event, :with_positive_balance)))

      service = described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "LegalEntity::PayoutMethod::WiseTransfer",
        details_attrs: valid_wise_attrs
      )

      expect(service.run).to be(false)
      expect(service.error_messages.sole).to eq(
        "The failed international wire payout for \"Train tickets\" can't be sent again as a Wise transfer. " \
        "Choose an ACH, check or wire method to send it again, or contact HCB to cancel the report."
      )
      expect(user.reload.default_payout_method).to eq(old_pm)
      expect(report.reload.legal_entity_payout_method).to eq(old_pm)
      expect(payout_holding.reload).to be_failed
    end

    it "still re-points a failed Wise payout to updated Wise details" do
      create(:event, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING)
      old_pm = seed_default(LegalEntity::PayoutMethod::WiseTransfer.new(valid_wise_attrs))
      report = create(:reimbursement_report, user:, event: create(:event), aasm_state: :reimbursed, currency: "CAD")
      wise_transfer = WiseTransfer.create!(
        event: create(:event), user:, amount_cents: 10_00, currency: "CAD", recipient_country: "CA",
        address_postal_code: "M5V2T6", recipient_name: "Fiona Hackworth", recipient_email: "fiona@example.com",
        payment_for: "Reimbursement", recipient_birthday: "01/15/1990", quoted_usd_amount_cents: 7_50 # skips generate_quote!, which needs a live exchange rate
      )
      payout_holding = failed_payout_holding_for(report, wise_transfer:)

      service = described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "LegalEntity::PayoutMethod::WiseTransfer",
        details_attrs: valid_wise_attrs.merge(address_line1: "2 Main St"),
        replacing: old_pm
      )

      expect(service.run).to be(true)
      expect(report.reload.legal_entity_payout_method).to eq(user.reload.default_payout_method)
      expect(payout_holding.reload).to be_settled
    end

    it "lets a non-default Wise method be edited alongside a failed non-Wise payout, since that payout stays where it is" do
      create(:event, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING)
      default_pm = seed_default(LegalEntity::PayoutMethod::AchTransfer.new(valid_ach_attrs))
      wise_pm = user.personal_legal_entity.payout_methods.create!(default: false, details: LegalEntity::PayoutMethod::WiseTransfer.new(valid_wise_attrs))
      report = create(:reimbursement_report, user:, event: create(:event), aasm_state: :reimbursed)
      payout_holding = failed_payout_holding_for(report)

      service = described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "LegalEntity::PayoutMethod::WiseTransfer",
        details_attrs: valid_wise_attrs.merge(address_line1: "2 Main St"),
        make_default: false,
        replacing: wise_pm
      )

      expect(service.run).to be(true)
      expect(report.reload.legal_entity_payout_method).to eq(default_pm)
      expect(payout_holding.reload).to be_failed
    end

    it "lets a non-default Wise method be added alongside a failed non-Wise payout, since nothing is re-pointed to it" do
      create(:event, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING)
      old_pm = seed_default(LegalEntity::PayoutMethod::AchTransfer.new(valid_ach_attrs))
      report = create(:reimbursement_report, user:, event: create(:event), aasm_state: :reimbursed)
      payout_holding = failed_payout_holding_for(report)

      service = described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "LegalEntity::PayoutMethod::WiseTransfer",
        details_attrs: valid_wise_attrs,
        make_default: false
      )

      expect(service.run).to be(true)
      expect(report.reload.legal_entity_payout_method).to eq(old_pm)
      expect(payout_holding.reload).to be_failed
    end

    it "re-points reports with a failed payout to the corrected method" do
      seed_default(LegalEntity::PayoutMethod::AchTransfer.new(valid_ach_attrs))
      report = create(:reimbursement_report, user:, event: create(:event), aasm_state: :reimbursed)
      old_pm = report.legal_entity_payout_method
      Reimbursement::PayoutHolding.insert_all([{
                                                reimbursement_reports_id: report.id, amount_cents: 100,
                                                aasm_state: "failed", created_at: Time.current, updated_at: Time.current
                                              }])

      service = described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "LegalEntity::PayoutMethod::AchTransfer",
        details_attrs: valid_ach_attrs,
        replacing: old_pm
      )

      expect(service.run).to be(true)
      new_pm = user.reload.default_payout_method
      expect(new_pm).not_to eq(old_pm)
      expect(report.reload.legal_entity_payout_method).to eq(new_pm)
    end

    it "re-points draft reports to the corrected method" do
      seed_default(LegalEntity::PayoutMethod::AchTransfer.new(valid_ach_attrs))
      report = create(:reimbursement_report, user:, event: create(:event), aasm_state: :draft)
      old_pm = report.legal_entity_payout_method

      service = described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "LegalEntity::PayoutMethod::AchTransfer",
        details_attrs: valid_ach_attrs,
        replacing: old_pm
      )

      expect(service.run).to be(true)
      new_pm = user.reload.default_payout_method
      expect(new_pm).not_to eq(old_pm)
      expect(report.reload.legal_entity_payout_method).to eq(new_pm)
    end

    it "re-points a draft with mileage but keeps it in USD when the new method pays another currency" do
      seed_default(LegalEntity::PayoutMethod::AchTransfer.new(valid_ach_attrs))
      report = create(:reimbursement_report, user:, event: create(:event))
      create(:reimbursement_expense, report:, type: "Reimbursement::Expense::Mileage")

      described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "LegalEntity::PayoutMethod::WiseTransfer",
        details_attrs: valid_wise_attrs
      ).run!

      expect(report.reload).to have_attributes(legal_entity_payout_method: user.reload.default_payout_method, currency: "USD")
      expect(report).to be_mismatched_currency
    end

    it "leaves healthy in-flight reports pinned to their own payout method on update" do
      seed_default(LegalEntity::PayoutMethod::AchTransfer.new(valid_ach_attrs))
      report = create(:reimbursement_report, user:, event: create(:event), aasm_state: :reimbursement_requested)
      old_pm = report.legal_entity_payout_method

      described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "LegalEntity::PayoutMethod::AchTransfer",
        details_attrs: valid_ach_attrs
      ).run

      expect(report.reload.legal_entity_payout_method).to eq(old_pm)
    end

    it "reports a payment that can't be retried without aborting the save or the other retries" do
      stuck, retried = Array.new(2) do
        create(:payment, payee: create(:payee, legal_entity: user.personal_legal_entity)).tap do |payment|
          create(:payment_attempt, :failed, payment:)
          payment.update_columns(aasm_state: "sent")
        end
      end

      allow_any_instance_of(Payment::Attempt).to receive(:legal_entity_payable)
      # Raises after the attempt is inserted, so its row has to be rolled back.
      allow_any_instance_of(Payment::Attempt).to receive(:create_transfer!) do |attempt|
        raise ArgumentError, "can't be retried" if attempt.payment_id == stuck.id
      end

      # safely re-raises in test, so have it report like it does in production.
      reported = []
      allow(Safely).to receive(:raise_envs).and_return([])
      allow(Safely).to receive(:report_exception) { |e, **| reported << e.message }

      service = described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "LegalEntity::PayoutMethod::AchTransfer",
        details_attrs: valid_ach_attrs
      )

      # Like UsersController#update, which runs this inside its own transaction.
      expect(ActiveRecord::Base.transaction { service.run }).to be(true)

      expect(reported).to eq(["can't be retried"])
      expect(user.reload.default_payout_method).to eq(service.payout_method)
      expect(stuck.attempts.reload.map(&:aasm_state)).to eq(["failed"])
      expect(retried.attempts.reload.map(&:aasm_state)).to eq(["pending", "failed"])
    end
  end

  describe "editing with `replacing:`" do
    before do
      stub_request(:get, /api\.column\.com\/institutions/)
        .to_return(status: 200, body: { country_code: "GB" }.to_json, headers: { "Content-Type" => "application/json" })
    end

    it "creates a new record and archives the one being replaced (never mutates or destroys)" do
      old = seed_default(LegalEntity::PayoutMethod::AchTransfer.new(valid_ach_attrs))

      service = described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "LegalEntity::PayoutMethod::AchTransfer",
        details_attrs: { account_number: "99999999", routing_number: "021000021" },
        make_default: old.default?,
        replacing: old
      )

      expect(service.run).to be(true)

      # The old record is archived (kept for audit / report snapshots), not destroyed.
      expect(LegalEntity::PayoutMethod.exists?(old.id)).to be(true)
      expect(old.reload.archived).to be(true)
      expect(old).not_to be_default

      new_pm = user.reload.default_payout_method
      expect(new_pm).not_to eq(old)
      expect(new_pm).not_to be_archived
      expect(new_pm.details.account_number).to eq("99999999")
    end

    it "moves only the reports on the replaced method when it is not the default" do
      default_pm = seed_default(LegalEntity::PayoutMethod::AchTransfer.new(valid_ach_attrs))
      other_pm = user.personal_legal_entity.payout_methods.create!(default: false, details: LegalEntity::PayoutMethod::AchTransfer.new(account_number: "99999999", routing_number: "021000021"))
      on_other = create(:reimbursement_report, user:, event: create(:event), aasm_state: :draft, legal_entity_payout_method: other_pm)
      on_default = create(:reimbursement_report, user:, event: create(:event), aasm_state: :draft)
      failed_on_default = create(:reimbursement_report, user:, event: create(:event), aasm_state: :reimbursed)
      Reimbursement::PayoutHolding.insert_all([{
                                                reimbursement_reports_id: failed_on_default.id, amount_cents: 100,
                                                aasm_state: "failed", created_at: Time.current, updated_at: Time.current
                                              }])

      described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "LegalEntity::PayoutMethod::AchTransfer",
        details_attrs: { account_number: "88888888", routing_number: "021000021" },
        make_default: false,
        replacing: other_pm
      ).run

      replacement = user.personal_legal_entity.payout_methods.unarchived.where(default: false).sole
      expect(on_other.reload.legal_entity_payout_method).to eq(replacement)
      expect(on_default.reload.legal_entity_payout_method).to eq(default_pm)
      expect(failed_on_default.reload.legal_entity_payout_method).to eq(default_pm)
      expect(failed_on_default.payout_holding).to be_failed
    end

    it "moves failed and draft reports off other methods when the replacement is the default" do
      default_pm = seed_default(LegalEntity::PayoutMethod::AchTransfer.new(valid_ach_attrs))
      other_pm = user.personal_legal_entity.payout_methods.create!(default: false, details: LegalEntity::PayoutMethod::AchTransfer.new(account_number: "99999999", routing_number: "021000021"))
      failed_on_other = create(:reimbursement_report, user:, event: create(:event), aasm_state: :reimbursed, legal_entity_payout_method: other_pm)
      Reimbursement::PayoutHolding.insert_all([{
                                                reimbursement_reports_id: failed_on_other.id, amount_cents: 100,
                                                aasm_state: "failed", created_at: Time.current, updated_at: Time.current
                                              }])

      described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "LegalEntity::PayoutMethod::AchTransfer",
        details_attrs: { account_number: "88888888", routing_number: "021000021" },
        make_default: true,
        replacing: default_pm
      ).run

      expect(failed_on_other.reload.legal_entity_payout_method).to eq(user.reload.default_payout_method)
      expect(failed_on_other.payout_holding).to be_settled
    end

    it "keeps the new record as default when the replaced one was default" do
      old = seed_default(LegalEntity::PayoutMethod::AchTransfer.new(valid_ach_attrs))

      described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "LegalEntity::PayoutMethod::AchTransfer",
        details_attrs: valid_ach_attrs,
        make_default: old.default?,
        replacing: old
      ).run

      expect(user.personal_legal_entity.payout_methods.where(default: true).count).to eq(1)
      expect(user.reload.default_payout_method).to be_default
    end

    it "repoints a draft report from the replaced method to the new one" do
      old = seed_default(LegalEntity::PayoutMethod::AchTransfer.new(valid_ach_attrs))
      report = create(:reimbursement_report, user:, event: create(:event), aasm_state: :draft)
      expect(report.legal_entity_payout_method).to eq(old)

      described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "LegalEntity::PayoutMethod::AchTransfer",
        details_attrs: valid_ach_attrs,
        make_default: old.default?,
        replacing: old
      ).run

      new_pm = user.reload.default_payout_method
      expect(report.reload.legal_entity_payout_method).to eq(new_pm)
    end
  end

  describe "#run!" do
    it "raises ActiveRecord::RecordInvalid when the update is invalid" do
      service = described_class.new(
        legal_entity: user.personal_legal_entity,
        details_type: "LegalEntity::PayoutMethod::AchTransfer",
        details_attrs: { account_number: "12345678", routing_number: "nope" }
      )

      expect { service.run! }.to raise_error(ActiveRecord::RecordInvalid)
    end
  end
end
