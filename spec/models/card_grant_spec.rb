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
        grant.update!(status: :converted_to_reimbursement)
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

  describe "acceptance methods" do
    before do
      allow_any_instance_of(CardGrant).to receive(:transfer_money)
    end

    it "is invalid when neither acceptance method is enabled explicitly" do
      event = create(:event)
      card_grant = build(:card_grant, event:, allow_stripe_card: false, allow_reimbursement_report: false)

      expect(card_grant).to be_invalid
      expect(card_grant.errors[:base]).to include(
        "At least one acceptance method (virtual card or reimbursement report) must be enabled"
      )
    end

    it "is invalid when both methods are disabled via inheritance from the setting" do
      event = create(:event)
      create(:card_grant_setting, event:, allow_stripe_card: true, allow_reimbursement_report: false)
      # Only stripe card is disabled per-grant; reimbursement inherits the setting's false.
      card_grant = build(:card_grant, event:, allow_stripe_card: false)

      expect(card_grant).to be_invalid
    end

    it "is valid when only reimbursement acceptance is enabled" do
      event = create(:event)
      card_grant = build(:card_grant, event:, allow_stripe_card: false, allow_reimbursement_report: true)

      expect(card_grant).to be_valid
    end

    it "leaves unset methods NULL and resolves them from the event setting (inherit-live)" do
      event = create(:event)
      create(:card_grant_setting, event:, allow_stripe_card: false, allow_reimbursement_report: true)

      card_grant = create(:card_grant, event:)

      expect(card_grant.allow_stripe_card).to be_nil
      expect(card_grant.allow_reimbursement_report).to be_nil
      expect(card_grant.effective_allow_stripe_card).to eq(false)
      expect(card_grant.effective_allow_reimbursement_report).to eq(true)
    end

    it "keeps an explicitly set acceptance method over the event default" do
      event = create(:event)
      create(:card_grant_setting, event:, allow_stripe_card: true, allow_reimbursement_report: false)

      card_grant = create(:card_grant, event:, allow_reimbursement_report: true)

      expect(card_grant.allow_reimbursement_report).to eq(true)
      expect(card_grant.effective_allow_reimbursement_report).to eq(true)
      expect(card_grant.effective_allow_stripe_card).to eq(true) # still inherited
    end

    it "drops card-only options on a reimbursement-only grant even when submitted" do
      event = create(:event)
      card_grant = create(:card_grant, :pending_invite, event:, allow_stripe_card: false, allow_reimbursement_report: true, one_time_use: true, pre_authorization_required: true)

      expect(card_grant.one_time_use).to be(false)
      expect(card_grant.pre_authorization_required).to be(false)
      expect(card_grant.pre_authorization).to be_nil
    end

    it "defaults effective_allow_reimbursement_report to true when no setting exists yet" do
      event = create(:event)
      expect(event.card_grant_setting).to be_nil

      card_grant = event.card_grants.build

      expect(card_grant.effective_allow_stripe_card).to eq(true)
      expect(card_grant.effective_allow_reimbursement_report).to eq(true)
    end

    it "materializes an inherited method when the other method is explicitly disabled so settings changes can't strand the grant" do
      event = create(:event)
      setting = create(:card_grant_setting, event:, allow_stripe_card: true, allow_reimbursement_report: true)

      card_grant = create(:card_grant, :pending_invite, event:, allow_stripe_card: false)
      expect(card_grant.allow_reimbursement_report).to eq(true)

      setting.update!(allow_reimbursement_report: false)
      expect(card_grant.reload.effective_allow_reimbursement_report).to eq(true)
    end

    it "keeps card-only options when a virtual card is allowed" do
      event = create(:event)
      card_grant = create(:card_grant, :pending_invite, event:, allow_stripe_card: true, pre_authorization_required: true)

      expect(card_grant.pre_authorization_required).to be(true)
      expect(card_grant.pre_authorization).to be_present
    end
  end

  describe "#create_stripe_card" do
    it "does not issue a card once the grant is no longer active" do
      event = create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate)
      create(:card_grant_setting, event:)
      card_grant = create(:card_grant, :pending_invite, event:, amount_cents: 10_00, allow_reimbursement_report: true)
      card_grant.convert_to_reimbursement_report!(accepted_by: card_grant.user)

      expect(StripeCardService::Create).not_to receive(:new)
      card_grant.create_stripe_card("127.0.0.1")

      expect(card_grant.reload.stripe_card).to be_nil
    end
  end

  describe "#convert_to_reimbursement_report!" do
    let(:event) { create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate) }

    before { create(:card_grant_setting, event:) }

    def pending_grant(**overrides)
      create(:card_grant, :pending_invite, event:, amount_cents: 10_00, allow_reimbursement_report: true, **overrides)
    end

    it "transitions into the converted state, returns funds, and opens a report" do
      grant = pending_grant

      expect { grant.convert_to_reimbursement_report!(accepted_by: grant.user) }
        .to change(Reimbursement::Report, :count).by(1)

      expect(grant.reload).to be_converted_to_reimbursement
      expect(grant).not_to be_canceled
      expect(grant.balance.cents).to eq(0)
    end

    it "attributes the returned funds to the accepting user rather than the system user" do
      grant = pending_grant

      grant.convert_to_reimbursement_report!(accepted_by: grant.user)

      expect(grant.withdrawal_disbursements.last.requested_by).to eq(grant.user)
    end

    it "guards against a double conversion so retries can't spawn a second report" do
      grant = pending_grant
      grant.convert_to_reimbursement_report!(accepted_by: grant.user)

      expect { grant.convert_to_reimbursement_report!(accepted_by: grant.user) }
        .to raise_error(ArgumentError, /already/)
      expect(Reimbursement::Report.where(card_grant: grant).count).to eq(1)
    end

    it "refuses to convert a grant with no remaining balance" do
      grant = pending_grant
      grant.zero!(requested_by: grant.user)

      expect { grant.convert_to_reimbursement_report!(accepted_by: grant.user) }
        .to raise_error(ArgumentError, /non-zero balance/)
    end

    it "passes canceled_by when canceling an already-activated stripe card" do
      grant = create(:card_grant, event:, amount_cents: 10_00, allow_reimbursement_report: true)
      expect_any_instance_of(StripeCard).to receive(:cancel!).with(canceled_by: grant.user)

      grant.convert_to_reimbursement_report!(accepted_by: grant.user)
    end
  end

  describe "#state / #state_text" do
    before do
      allow_any_instance_of(CardGrant).to receive(:transfer_money)
    end

    it "reports converted grants as success via the explicit AASM state" do
      event = create(:event)
      card_grant = create(:card_grant, event:, allow_reimbursement_report: true)
      create(:reimbursement_report, event:, user: card_grant.user, card_grant:)
      card_grant.update_column(:status, CardGrant.statuses[:converted_to_reimbursement])

      card_grant.reload
      expect(card_grant).to be_converted_to_reimbursement
      expect(card_grant).not_to be_canceled
      expect(card_grant.state).to eq("success")
      expect(card_grant.state_text).to eq("Converted to reimbursement")
    end

    it "does not read a plain canceled grant as converted" do
      event = create(:event)
      card_grant = create(:card_grant, :pending_invite, event:)
      card_grant.update_column(:status, CardGrant.statuses[:canceled])

      expect(card_grant.reload).not_to be_converted_to_reimbursement
      expect(card_grant.state).to eq("muted")
      expect(card_grant.state_text).to eq("Returned")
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
