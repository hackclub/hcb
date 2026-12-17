# frozen_string_literal: true

require "rails_helper"

RSpec.describe HcbCodePolicy, type: :policy do
  describe "#show?" do
    let(:event) { create(:event, is_public: true) }
    let(:cardholder) { create(:stripe_cardholder) }
    let(:card) { create(:stripe_card, :with_stripe_id, event:, stripe_cardholder: cardholder) }
    let(:hcb_code) do
      create(
        :canonical_pending_transaction,
        event:,
        raw_pending_stripe_transaction: create(:raw_pending_stripe_transaction, stripe_card: card)
      ).local_hcb_code
    end

    def show?(user, record = hcb_code)
      described_class.new(record, user:).apply(:show?)
    end

    context "when signed out" do
      it "is not allowed" do
        expect(show?(nil)).to be(false)
      end

      it "does not look up the organizations or the cardholder" do
        expect(hcb_code).not_to receive(:events)
        expect(hcb_code).not_to receive(:stripe_cardholder)

        show?(nil)
      end
    end

    it "is allowed for an auditor outside the organization" do
      expect(show?(create(:user, :make_auditor))).to be(true)
    end

    it "is allowed for a reader in the organization" do
      reader = create(:organizer_position, event:, role: :reader).user

      expect(show?(reader)).to be(true)
    end

    it "is allowed for the cardholder outside the organization" do
      expect(show?(cardholder.user)).to be(true)
    end

    it "is not allowed for a user outside the organization" do
      expect(show?(create(:user))).to be(false)
    end

    it "is not allowed for a manager of another organization" do
      manager = create(:organizer_position, event: create(:event), role: :manager).user

      expect(show?(manager)).to be(false)
    end

    it "is not allowed for a user outside the organization when there is no cardholder" do
      hcb_code_without_cardholder = create(:canonical_pending_transaction, event:).local_hcb_code

      expect(show?(create(:user), hcb_code_without_cardholder)).to be(false)
    end
  end

  describe "#user_made_purchase?" do
    let(:hcb_code) { create(:canonical_pending_transaction).local_hcb_code }

    context "when the charge's cardholder can't be resolved" do
      before do
        allow(hcb_code).to receive_messages(stripe_card?: true, stripe_cardholder: nil)
      end

      it "does not treat a signed out visitor as the purchaser" do
        expect(described_class.new(hcb_code, user: nil).apply(:user_made_purchase?)).to be(false)
      end

      it "does not authorize a signed out visitor to attach a receipt" do
        expect(described_class.new(hcb_code, user: nil).apply(:attach_receipt?)).to be_falsey
      end

      it "does not authorize a signed out visitor through ReceiptablePolicy" do
        expect(ReceiptablePolicy.new(hcb_code, user: nil).apply(:mark_no_or_lost?)).to be_falsey
      end

      it "does not treat an unrelated signed in user as the purchaser" do
        expect(described_class.new(hcb_code, user: create(:user)).apply(:user_made_purchase?)).to be(false)
      end
    end

    it "treats the cardholder's own user as the purchaser" do
      cardholder = create(:stripe_cardholder)
      allow(hcb_code).to receive_messages(stripe_card?: true, stripe_cardholder: cardholder)

      expect(described_class.new(hcb_code, user: cardholder.user).apply(:user_made_purchase?)).to be(true)
    end
  end
end
