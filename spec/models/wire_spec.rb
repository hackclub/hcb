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
    let(:event) { create(:event, :with_positive_balance) }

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

  describe "small wire fees" do
    # Admins may create wires under the minimum, like ops does.
    let(:admin) { create(:user, :make_admin) }
    let(:clearinghouse) { create(:event, :with_positive_balance, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING) }
    let(:report_event) { create(:event) }

    before do
      stub_request(:get, "https://api.column.com/institutions/DEUTDEDB")
        .to_return_json(status: 200, body: { country_code: "DE" })
    end

    def reimbursement_wire(report_event:, amount_cents: 100_00)
      wire = create(:wire, :pending, event: clearinghouse, amount_cents:, user: admin)
      report = create(:reimbursement_report, event: report_event)
      Reimbursement::PayoutHolding.create!(report:, amount_cents:, aasm_state: :sent, wire:)
      wire.reload
    end

    describe "#small_wire_fee_event" do
      it "is the wire's own organization for a normal wire" do
        event = create(:event, :with_positive_balance)
        wire = create(:wire, :pending, event:, user: admin)

        expect(wire.small_wire_fee_event).to eq(event)
      end

      it "is the report's organization for a reimbursement wire" do
        expect(reimbursement_wire(report_event:).small_wire_fee_event).to eq(report_event)
      end

      it "is nil for a clearinghouse wire with no payout holding" do
        wire = create(:wire, :pending, event: clearinghouse, user: admin)

        expect(wire.small_wire_fee_event).to be_nil
      end

      it "is nil when the report has no organization" do
        expect(reimbursement_wire(report_event: nil).small_wire_fee_event).to be_nil
      end
    end

    describe "#fee_chargeable?" do
      it "checks the fee waiver on the report's organization, not the clearinghouse" do
        wire = reimbursement_wire(report_event:)
        allow_any_instance_of(Event).to receive(:wire_fee_waived?) { |event| event.id == report_event.id }

        expect(wire.fee_chargeable?).to be(false)
      end

      it "is true for a reimbursement wire under the minimum whose report's organization isn't waived" do
        wire = reimbursement_wire(report_event:)
        allow_any_instance_of(Event).to receive(:wire_fee_waived?) { |event| event.id == clearinghouse.id }

        expect(wire.fee_chargeable?).to be(true)
      end

      it "is false when there's no organization to charge" do
        wire = create(:wire, :pending, event: clearinghouse, amount_cents: 100_00, user: admin)
        allow_any_instance_of(Event).to receive(:wire_fee_waived?).and_return(false)

        expect(wire.fee_chargeable?).to be(false)
      end
    end
  end

  describe "#mark_approved" do
    it "tells the payment attempt whether the small wire fee was charged" do
      wire = build(:wire, :pending, send_email_notification: false)
      attempt = double("payment_attempt", present?: true)
      allow(wire).to receive(:payment_attempt).and_return(attempt)

      expect(attempt).to receive(:mark_sent!).with(true)
      wire.mark_approved(true)
    end

    it "defaults to no fee" do
      wire = build(:wire, :pending, send_email_notification: false)
      attempt = double("payment_attempt", present?: true)
      allow(wire).to receive(:payment_attempt).and_return(attempt)

      expect(attempt).to receive(:mark_sent!).with(false)
      wire.mark_approved
    end
  end
end
