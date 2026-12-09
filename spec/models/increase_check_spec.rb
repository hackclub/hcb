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

  describe "public activity" do
    let(:event) { create(:event, :with_positive_balance) }
    let(:check) do
      IncreaseCheck.create!(
        event:,
        user: create(:user),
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

    def activities(key)
      PublicActivity::Activity.where(trackable: check, key:)
    end

    describe "#mark_rejected!" do
      it "credits the rejection to whoever rejected it, not the sender" do
        admin = create(:user, :make_admin)

        PublicActivity.with_tracking { check.mark_rejected!(admin) }

        expect(activities("increase_check.rejected").sole.owner).to eq(admin)
      end

      it "logs the rejection with no owner when nobody is given" do
        PublicActivity.with_tracking { check.mark_rejected! }

        expect(activities("increase_check.rejected").sole.owner).to be_nil
      end
    end
  end
end
