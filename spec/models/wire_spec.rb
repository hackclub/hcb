# frozen_string_literal: true

require "rails_helper"

RSpec.describe Wire, type: :model do
  describe "bic_code" do
    it "normalizes whitespace and case" do
      expect(Wire.new(bic_code: " deutdedb ").bic_code).to eq("DEUTDEDB")
    end

    it "rejects a BIC with a prefix and never asks Column about it" do
      expect(ColumnService).not_to receive(:get)

      wire = build(:wire, event: create(:event), bic_code: "../../entities/ABCDDE11")

      expect(wire).not_to be_valid
      expect(wire.errors[:bic_code]).to include("is not a valid SWIFT / BIC code")
    end

    it "looks up the bank country for a valid BIC" do
      expect(ColumnService).to receive(:get).with("/institutions/DEUTDEDB").at_least(:once).and_return("country_code" => "DE")

      expect(build(:wire, bic_code: "DEUTDEDB").bank_country).to eq("DE")
    end

    it "asks Column once per BIC however many validations need the bank country" do
      expect(ColumnService).to receive(:get).with("/institutions/DEUTDEDB").once.and_return("country_code" => "DE")

      wire = build(:wire, bic_code: "DEUTDEDB")

      2.times { expect(wire.bank_country).to eq("DE") }
    end

    it "asks Column again after a failed lookup instead of remembering the fallback" do
      calls = 0
      allow(ColumnService).to receive(:get).with("/institutions/DEUTDEDB") do
        calls += 1
        raise Faraday::ConnectionFailed, "timeout" if calls == 1

        { "country_code" => "DE" }
      end

      wire = build(:wire, bic_code: "DEUTDEDB", recipient_country: :FR)

      expect(wire.bank_country).to eq("FR")
      expect(wire.bank_country).to eq("DE")
    end
  end

  describe "account_number" do
    let(:event) { create(:event) }

    before { allow(ColumnService).to receive(:get).and_return("country_code" => "DE") }

    it "is needed, and says so once, whether or not the bank's country has a format" do
      [:DE, :CA].each do |country|
        allow(ColumnService).to receive(:get).and_return("country_code" => country.to_s)
        wire = build(:wire, event:, account_number: "", recipient_country: country)

        expect(wire).not_to be_valid
        expect(wire.errors[:account_number]).to eq(["can't be blank"])
      end
    end

    it "has to match the format of the bank's country" do
      wire = build(:wire, event:, account_number: "12345")

      expect(wire).not_to be_valid
      expect(wire.errors[:account_number]).to eq(["does not meet the required format for this country"])
    end
  end

  describe "the wire minimum" do
    let_it_be(:event) { create(:event, :with_positive_balance) }

    before { allow(ColumnService).to receive(:get).and_return("country_code" => "DE") }

    it "applies to a wire that isn't for a payment" do
      wire = build(:wire, event:, amount_cents: 499_99)

      expect(wire).not_to be_valid
      expect(wire.errors[:amount]).to include(/must be more than or equal to \$500/)
    end

    it "doesn't apply to a payment's wire" do
      expect(build(:wire, event:, amount_cents: 1_00, payment_attempt: Payment::Attempt.new)).to be_valid
    end
  end

  describe "legal_type" do
    let_it_be(:event) { create(:event, :with_positive_balance) }

    before { allow(ColumnService).to receive(:get).and_return("country_code" => "DE") }

    it "rejects a value Column doesn't support" do
      wire = build(:wire, event:, recipient_information: { "legal_type" => "alien" })

      expect(wire).not_to be_valid
      expect(wire.errors[:legal_type]).to include("must be business, nonprofit, individual or sole proprietor.")
    end

    it "accepts every value the form offers, and a blank one" do
      [*HasWireRecipient::LEGAL_TYPE_FIELD[:options].values, "", nil].each do |legal_type|
        expect(build(:wire, event:, legal_type:)).to be_valid
      end
    end

    it "rejects changing a saved wire to an unsupported value" do
      wire = create(:wire, event:, legal_type: "business")

      expect(wire.update(legal_type: "alien")).to be(false)
      expect(wire.errors[:legal_type]).to be_present
    end

    it "doesn't block a wire already saved with an unsupported value from being rejected" do
      wire = create(:wire, event:)
      wire.update_columns(recipient_information: { "legal_type" => "alien" })

      Wire.find(wire.id).mark_rejected!

      expect(wire.reload).to be_rejected
    end
  end

  describe "purpose_code" do
    let_it_be(:event) { create(:event, :with_positive_balance) }

    before { allow(ColumnService).to receive(:get).and_return("country_code" => "IN") }

    def build_wire(purpose_code, **attrs)
      build(:wire, event:, recipient_country: :IN, address_postal_code: "110001", recipient_information: { "purpose_code" => purpose_code }, **attrs)
    end

    it "rejects a restricted code for the recipient's country" do
      wire = build_wire("P1302")

      expect(wire).not_to be_valid
      expect(wire.errors[:purpose_code]).to include("can not be used on HCB, please use a more specific purpose code or contact us.")
    end

    it "accepts an unrestricted code" do
      expect(build_wire("P0802")).to be_valid
    end

    it "doesn't raise when the recipient's country is missing" do
      expect { build_wire("P1302", recipient_country: nil).valid? }.not_to raise_error
    end
  end

  describe "#beneficiary_phone" do
    # Column rejects E.164 and space-separated numbers; it wants `+CC-...`.
    def beneficiary_phone_for(country, phone)
      Wire.new(recipient_country: country, recipient_information: { "phone" => phone }).send(:beneficiary_phone)
    end

    it "formats an E.164 number with dashes after the country code" do
      expect(beneficiary_phone_for("BR", "+5521987654321")).to eq("+55-21-98765-4321")
    end

    it "adds the recipient country's calling code to a national number" do
      expect(beneficiary_phone_for("IN", "98765 43210")).to eq("+91-98765-43210")
    end

    it "passes through a number it can't parse" do
      expect(beneficiary_phone_for("IN", "not a phone")).to eq("not a phone")
    end

    it "is nil when no phone was collected" do
      expect(beneficiary_phone_for("IN", nil)).to be_nil
    end
  end

  describe "ledger" do
    let_it_be(:event) { create(:event, :with_positive_balance) }

    def create_transfer
      # A wire looks up its bank's country from the BIC on Column.
      stub_request(:get, /api\.column\.com\/institutions\//)
        .to_return(status: 200, body: '{"country_code": "DE"}', headers: { "Content-Type" => "application/json" })
      create(:wire, event:)
    end

    it "writes the event's ledger" do
      expect(create_transfer.reload.ledger).to eq(event.ledger)
    end

    # Validation rather than a save, since a payment recipient can't move to
    # another organization.
    it "rewrites the ledger when the event changes" do
      transfer = create_transfer
      new_event = create(:event)

      transfer.event = new_event
      transfer.validate

      expect(transfer.ledger).to eq(new_event.ledger)
    end

    it "is invalid without a ledger" do
      transfer = create_transfer
      transfer.ledger = nil

      expect(transfer).not_to be_valid
      expect(transfer.errors[:ledger]).to include("must exist")
    end
  end

  describe ".usd_amount_cents_by_id" do
    let_it_be(:event) { create(:event, :with_positive_balance) }

    before do
      stub_request(:get, /api\.column\.com\/institutions\//)
        .to_return(status: 200, body: '{"country_code": "DE"}', headers: { "Content-Type" => "application/json" })
    end

    def create_wire(state, transactions, currency: "USD")
      wire = create(:wire, event:, aasm_state: state, currency:, amount_cents: 600_00)
      # Start from no transactions, then add exactly the ones the case needs.
      CanonicalPendingTransaction.where(hcb_code: wire.hcb_code).update_all(hcb_code: nil)
      if transactions.include?(:ct)
        create(:canonical_transaction, amount_cents: -100_00).update_columns(hcb_code: wire.hcb_code)
        create(:canonical_transaction, amount_cents: -5_00).update_columns(hcb_code: wire.hcb_code)
      end
      create(:canonical_pending_transaction, amount_cents: -77_00).update_columns(hcb_code: wire.hcb_code) if transactions.include?(:pt)
      wire
    end

    it "matches #usd_amount_cents for every wire" do
      wires = %w[pending approved rejected deposited failed].flat_map do |state|
        [[:ct], [:pt], [:ct, :pt], []].map { |transactions| create_wire(state, transactions) } +
          [create_wire(state, [], currency: "GBP")]
      end

      batch = Wire.usd_amount_cents_by_id(Wire.where(id: wires.map(&:id)))

      expect(batch).to eq(Wire.where(id: wires.map(&:id)).to_h { |wire| [wire.id, wire.usd_amount_cents] })
      expect(batch.values).to include(105_00, 77_00, 600_00)
    end
  end

  describe "#usd_amount_cents_estimate" do
    let_it_be(:event) { create(:event, :with_positive_balance) }

    before { allow(ColumnService).to receive(:get).and_return("country_code" => "DE") }

    def without_transactions(wire)
      CanonicalPendingTransaction.where(hcb_code: wire.hcb_code).update_all(hcb_code: nil)
      Wire.find(wire.id)
    end

    it "keeps the USD amount a wire in another currency was created at" do
      wire = create(:wire, event:, currency: "GBP", amount_cents: 600_00)

      expect(wire.reload.usd_amount_cents_estimate).to eq(MoneyService.convert_to_usd(600_00, "GBP"))
    end

    it "is empty for a USD wire" do
      expect(create(:wire, event:).reload.usd_amount_cents_estimate).to be_nil
    end

    it "follows an edit to the amount or currency" do
      wire = create(:wire, event:, currency: "GBP", amount_cents: 600_00)

      wire.update!(amount_cents: 700_00)
      expect(wire.usd_amount_cents_estimate).to eq(MoneyService.convert_to_usd(700_00, "GBP"))

      wire.update!(currency: "USD")
      expect(wire.usd_amount_cents_estimate).to be_nil
    end

    it "is used instead of a new conversion once the wire has no transaction" do
      wire = without_transactions(create(:wire, event:, currency: "GBP", amount_cents: 600_00))
      wire.update_columns(usd_amount_cents_estimate: 123_45)
      expect(MoneyService).not_to receive(:convert_to_usd)

      expect(wire.usd_amount_cents).to eq(123_45)
      expect(Wire.usd_amount_cents_by_id([wire])).to eq(wire.id => 123_45)
    end

    it "gives way to the transaction's amount" do
      wire = create(:wire, event:, currency: "GBP", amount_cents: 600_00)
      create(:canonical_transaction, amount_cents: -710_00).update_columns(hcb_code: wire.hcb_code)

      expect(Wire.find(wire.id).usd_amount_cents).to eq(710_00)
    end
  end

  describe "state timestamps" do
    let_it_be(:event) { create(:event, :with_positive_balance) }
    let(:wire) { create(:wire, event:) }

    before do
      allow(ColumnService).to receive(:get).and_return("country_code" => "DE")
      freeze_time
    end

    it "records the deposit, then the return" do
      wire.mark_approved!
      wire.mark_deposited!
      expect(wire.reload).to have_attributes(approved_at: Time.current, deposited_at: Time.current, failed_at: nil)

      travel 1.day
      wire.mark_failed!("Account closed")
      expect(wire.reload).to have_attributes(deposited_at: 1.day.ago, failed_at: Time.current)
    end

    it "records who canceled it" do
      user = create(:user)
      wire.cancel!(user)

      expect(wire.reload).to have_attributes(aasm_state: "rejected", rejected_at: Time.current, canceled_at: Time.current, canceled_by: user)
    end

    it "records a rejection, and doesn't call it a cancellation even after the wire was sent" do
      wire.mark_approved!
      wire.mark_rejected!

      expect(wire.reload).to have_attributes(rejected_at: Time.current, canceled_at: nil, canceled_by: nil)
    end
  end
end
