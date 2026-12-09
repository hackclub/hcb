# frozen_string_literal: true

require "rails_helper"

RSpec.describe IncreaseCheck do
  describe "ledger" do
    let(:event) { create(:event, :with_positive_balance) }

    def create_transfer
      IncreaseCheck.create!(
        event:,
        amount: 10_00,
        memo: "Venue deposit",
        payment_for: "Venue deposit",
        recipient_name: "Recipient",
        recipient_email: "recipient@example.com",
        address_line1: "1 Main St",
        address_city: "City",
        address_state: "CA",
        address_zip: "94000"
      )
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

  describe "#send_check!" do
    let(:event) { create(:event, :with_positive_balance) }

    def send_check(recipient_company:)
      check = IncreaseCheck.create!(
        event:,
        amount: 10_00,
        memo: "Venue deposit",
        payment_for: "Venue deposit",
        recipient_name: "Recipient",
        recipient_email: "recipient@example.com",
        recipient_company:,
        address_line1: "1 Main St",
        address_city: "City",
        address_state: "CA",
        address_zip: "94000"
      )
      sent = nil
      allow(ColumnService).to receive(:post) do |url, params|
        sent = params if url == "/transfers/checks/issue"
        # Also answers the account number that sending the check creates.
        { "id" => "col_#{check.id}", "status" => "issued", "account_number" => "987654321012", "routing_number" => "121145349" }
      end
      check.send_check!

      sent[:mail_check_request]
    end

    it "mails the check to the recipient's company" do
      expect(send_check(recipient_company: "Hack Club")[:payee_company]).to eq("Hack Club")
    end

    # Faraday form-encodes a nil value as an empty key, so leave it out instead.
    it "leaves out the company when there is none" do
      expect(send_check(recipient_company: " ")).not_to have_key(:payee_company)
    end

    it "rejects companies longer than Column allows" do
      check = IncreaseCheck.new(event:, amount: 10_00, recipient_company: "x" * 40)
      check.validate
      expect(check.errors[:recipient_company]).to be_empty

      check.recipient_company = "x" * 41
      check.validate
      expect(check.errors[:recipient_company]).to be_present
    end
  end
end
