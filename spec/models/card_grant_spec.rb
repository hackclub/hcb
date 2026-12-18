# frozen_string_literal: true

require "rails_helper"

RSpec.describe CardGrant, type: :model do
  describe "state scopes" do
    before do
      allow_any_instance_of(CardGrant).to receive(:transfer_money)
    end

    let(:event) { create(:event) }
    let!(:not_activated) { create(:card_grant, event:, stripe_card: nil) }
    let!(:accepted) { create(:card_grant, event:) }
    let!(:frozen) { create(:card_grant, event:, stripe_card: create(:stripe_card, :with_stripe_id, event:, stripe_status: "inactive", initially_activated: true)) }
    let!(:expired) { create(:card_grant, event:).tap { |grant| grant.update!(status: :expired) } }
    let!(:returned) { create(:card_grant, event:).tap { |grant| grant.update!(status: :canceled) } }
    let!(:converted) do
      create(:card_grant, event:).tap do |grant|
        grant.update!(status: :canceled)
        create(:reimbursement_report, event:, user: grant.user, card_grant: grant)
      end
    end
    let!(:fraudulent) do
      create(:card_grant, event:, pre_authorization_required: true).tap do |grant|
        grant.pre_authorization.update!(aasm_state: "fraudulent", product_url: "https://example.com")
      end
    end

    it "sorts each grant status into one state" do
      expect(event.card_grants.not_activated).to contain_exactly(not_activated)
      expect(event.card_grants.accepted).to contain_exactly(accepted)
      expect(event.card_grants.frozen).to contain_exactly(frozen)
      expect(event.card_grants.suspected_fraud).to contain_exactly(fraudulent)
      expect(event.card_grants.expired).to contain_exactly(expired)
      expect(event.card_grants.returned).to contain_exactly(returned)
      expect(event.card_grants.converted_to_reimbursement).to contain_exactly(converted)
    end

    it "treats a fraudulent pre-authorization as active when the event doesn't block suspected fraud" do
      event.card_grant_setting.update!(block_suspected_fraud: false)

      expect(event.card_grants.suspected_fraud).to be_empty
      expect(event.card_grants.accepted).to contain_exactly(accepted, fraudulent)
    end

    it "treats a card that went inactive before its first activation as frozen" do
      inactive_card = create(:stripe_card, :with_stripe_id, event:, stripe_status: "inactive", initially_activated: false)
      frozen_before_activation = create(:card_grant, event:, stripe_card: inactive_card)

      expect(event.card_grants.frozen).to contain_exactly(frozen, frozen_before_activation)
      expect(event.card_grants.accepted).to contain_exactly(accepted)
    end

    describe ".filter_by_state" do
      it "filters to the state" do
        expect(event.card_grants.filter_by_state("not_activated")).to contain_exactly(not_activated)
        expect(event.card_grants.filter_by_state("suspected_fraud")).to contain_exactly(fraudulent)
      end

      it "ignores unknown states" do
        expect(event.card_grants.filter_by_state("nonsense")).to contain_exactly(not_activated, accepted, frozen, expired, returned, converted, fraudulent)
        expect(event.card_grants.filter_by_state(nil)).to contain_exactly(not_activated, accepted, frozen, expired, returned, converted, fraudulent)
      end
    end
  end

  describe "ledger association" do
    # CardGrant has an after_create :transfer_money callback that triggers
    # DisbursementService::Create, which requires the source event to have
    # sufficient balance and creates actual disbursement records. We stub
    # this callback to test ledger creation in isolation without needing
    # to set up a full funded event with transactions.
    before do
      allow_any_instance_of(CardGrant).to receive(:transfer_money)
    end

    it "automatically creates a primary ledger after creation" do
      card_grant = create(:card_grant)

      expect(card_grant.ledger).to be_present
      expect(card_grant.ledger.primary?).to be true
      expect(card_grant.ledger.card_grant).to eq(card_grant)
    end

    it "has a primary ledger association" do
      card_grant = create(:card_grant)

      expect(card_grant).to respond_to(:ledger)
      expect(card_grant.ledger).to be_a(Ledger)
    end
  end

  describe "#frozen_by_one_time_use?" do
    let(:system_user) { User.find_or_create_by!(email: User::SYSTEM_USER_EMAIL) }

    before do
      allow_any_instance_of(CardGrant).to receive(:transfer_money)
      allow(User).to receive(:system_user).and_return(system_user)
    end

    context "when card is frozen by the system user on a one-time-use grant" do
      it "returns true" do
        card_grant = create(:card_grant, one_time_use: true)
        card_grant.stripe_card.update!(stripe_status: "inactive", initially_activated: true, last_frozen_by: system_user)

        expect(card_grant.state_text).to eq("Frozen")
        expect(card_grant.frozen_by_one_time_use?).to be(true)
      end
    end

    context "when card is frozen by a non-system user" do
      it "returns false" do
        card_grant = create(:card_grant, one_time_use: true)
        other_user = create(:user)
        card_grant.stripe_card.update!(stripe_status: "inactive", initially_activated: true, last_frozen_by: other_user)

        expect(card_grant.state_text).to eq("Frozen")
        expect(card_grant.frozen_by_one_time_use?).to be(false)
      end
    end

    context "when card is frozen with no last_frozen_by" do
      it "returns false" do
        card_grant = create(:card_grant, one_time_use: true)
        card_grant.stripe_card.update!(stripe_status: "inactive", initially_activated: true, last_frozen_by: nil)

        expect(card_grant.state_text).to eq("Frozen")
        expect(card_grant.frozen_by_one_time_use?).to be(false)
      end
    end

    context "when the grant is not one-time-use" do
      it "returns false even when one_time_use is nil" do
        card_grant = create(:card_grant, one_time_use: nil)
        card_grant.stripe_card.update!(stripe_status: "inactive", initially_activated: true, last_frozen_by: system_user)

        expect(card_grant.frozen_by_one_time_use?).to be(false)
      end
    end

    context "when card is inactive (never activated)" do
      it "returns false" do
        card_grant = create(:card_grant, one_time_use: true)
        card_grant.stripe_card.update!(stripe_status: "inactive", initially_activated: false, last_frozen_by: system_user)

        expect(card_grant.frozen_by_one_time_use?).to be(false)
      end
    end

    context "when the event is financially frozen or the user is locked" do
      it "returns false when event is financially frozen" do
        card_grant = create(:card_grant, one_time_use: true)
        card_grant.event.update!(financially_frozen: true)
        card_grant.stripe_card.update!(stripe_status: "inactive", initially_activated: true, last_frozen_by: system_user)

        expect(card_grant.frozen_by_one_time_use?).to be(false)
      end

      it "returns false when user is locked" do
        card_grant = create(:card_grant, one_time_use: true)
        card_grant.user.update!(locked_at: Time.current)
        card_grant.stripe_card.update!(stripe_status: "inactive", initially_activated: true, last_frozen_by: system_user)

        expect(card_grant.frozen_by_one_time_use?).to be(false)
      end
    end

    context "when there is no stripe card" do
      it "returns false" do
        card_grant = create(:card_grant, one_time_use: true, stripe_card: nil)

        expect(card_grant.frozen_by_one_time_use?).to be(false)
      end
    end
  end

  describe "#balance" do
    let(:event) { create(:event, :card_grant_event, :with_positive_balance) }
    let(:sender) { create(:user) }

    before do
      create(:organizer_position, event:, user: sender)
      allow_any_instance_of(CardGrant).to receive(:send_email)
    end

    it "is the grant's ledger balance" do
      card_grant = create(:card_grant, event:, amount_cents: 1_000, sent_by: sender, stripe_card: nil)

      expect(card_grant.balance).to eq(Money.new(1_000))
      expect(card_grant.balance_cents).to eq(card_grant.ledger.balance_cents)
    end

    # The settled transactions for a grant's funding are imported and mapped by
    # TransactionEngine::NightlyJob, but the pending transactions they settle
    # aren't marked settled until the next PendingEventMappingEngine::NightlyJob.
    # The legacy subledger balance counted the funding twice in between.
    it "doesn't double count funding that has settled before its pending transaction is marked settled" do
      card_grant = create(:card_grant, event:, amount_cents: 1_000, sent_by: sender, stripe_card: nil)
      disbursement = card_grant.disbursement

      create(:canonical_transaction, memo: disbursement.outgoing_disbursement.short_code_memo, amount_cents: -1_000)
      create(:canonical_transaction, memo: disbursement.incoming_disbursement.short_code_memo, amount_cents: 1_000)
      EventMappingEngine::Map::HcbCodes::Short.new.run

      expect(card_grant.subledger.legacy_balance_cents).to eq(2_000)
      expect(card_grant.balance_cents).to eq(1_000)

      PendingEventMappingEngine::Settle::IncomingDisbursementHcbCode.new.run

      expect(card_grant.balance_cents).to eq(1_000)
    end
  end

  describe "expiration_at validation" do
    before do
      allow_any_instance_of(CardGrant).to receive(:transfer_money)
    end

    it "accepts an expiration date within 2 years of creation" do
      card_grant = create(:card_grant, expiration_at: 1.year.from_now.to_date)
      expect(card_grant).to be_valid
    end

    it "accepts an expiration date exactly 2 years after creation" do
      card_grant = create(:card_grant, expiration_at: 2.years.from_now.to_date)
      expect(card_grant).to be_valid
    end

    it "rejects an expiration date more than 2 years after creation" do
      card_grant = create(:card_grant, expiration_at: Date.current)
      card_grant.expiration_at = 4.years.from_now.to_date
      expect(card_grant).not_to be_valid
      expect(card_grant.errors[:expiration_at]).to be_present
    end

    it "measures the limit from creation, not from the time of the edit" do
      card_grant = create(:card_grant, created_at: 18.months.ago, expiration_at: Date.current)

      card_grant.expiration_at = 5.months.from_now.to_date
      expect(card_grant).to be_valid

      card_grant.expiration_at = 7.months.from_now.to_date
      expect(card_grant).not_to be_valid
      expect(card_grant.errors[:expiration_at]).to be_present
    end

    it "does not re-validate an existing expiration when other attributes change" do
      card_grant = create(:card_grant, created_at: 3.years.ago, expiration_at: 2.years.ago.to_date)
      card_grant.update_column(:expiration_at, 1.year.from_now.to_date)

      card_grant.reload.purpose = "Updated purpose"
      expect(card_grant).to be_valid
    end

    it "uses a default expiration_at when not provided" do
      card_grant = create(:card_grant)
      expect(card_grant.expiration_at).to be_present
    end
  end
end
