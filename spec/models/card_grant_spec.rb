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

  describe "returned funds" do
    let(:event) { create(:event, :card_grant_event, :with_positive_balance) }
    let(:sender) { create(:user) }

    before do
      create(:organizer_position, event:, user: sender)
      allow_any_instance_of(CardGrant).to receive(:send_email)
      allow(event.ledger).to receive(:fronted_fee_balance_cents).and_return(0)
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
    end

    def settle_transfers
      Disbursement.where(event:).find_each do |disbursement|
        create(:canonical_transaction, memo: disbursement.outgoing_disbursement.short_code_memo, amount_cents: -disbursement.amount)
        create(:canonical_transaction, memo: disbursement.incoming_disbursement.short_code_memo, amount_cents: disbursement.amount)
      end
      EventMappingEngine::Map::HcbCodes::Short.new.run
      PendingEventMappingEngine::Settle::IncomingDisbursementHcbCode.new.run
      PendingEventMappingEngine::Settle::OutgoingDisbursementHcbCode.new.run
    end

    {
      "withdrawn"                           => [->(grant) { grant.withdraw!(amount_cents: 300_00) }, 700_00],
      "canceled"                            => [->(grant) { grant.cancel! }, 0],
      "expired"                             => [->(grant) { grant.expire! }, 0],
      "converted to a reimbursement report" => [->(grant) { grant.convert_to_reimbursement_report! }, 0]
    }.each do |returned, (return_funds, spent_cents)|
      it "refunds the grant's expense when its funds are #{returned}" do
        grant = create(:card_grant, event:, amount_cents: 1_000_00, sent_by: sender, stripe_card: nil)
        return_funds.call(grant)
        settle_transfers
        statement = Event::StatementOfActivity.new(event, start_date_param: "1970-01-01")

        expect(event.ledger.revenue_cents).to eq(1_000_00)
        expect(event.ledger.expenses_cents).to eq(spent_cents)
        expect(event.ledger.revenue_cents - event.ledger.expenses_cents).to eq(event.ledger.available_balance_cents)
        expect(event.total_raised).to eq(1_000_00)
        expect(event.total_spent_cents).to eq(spent_cents)
        expect(statement.total_revenue).to eq(1_000_00)
        expect(statement.total_expense).to eq(-spent_cents)
        expect(statement.total_revenue + statement.total_expense).to eq(statement.net_asset_change)
      end
    end

    it "only refunds within a statement's date range" do
      grant = create(:card_grant, event:, amount_cents: 1_000_00, sent_by: sender, stripe_card: nil)
      grant.cancel!
      settle_transfers
      CanonicalTransaction.where(memo: grant.withdrawal_disbursements.first.incoming_disbursement.short_code_memo).update_all(date: 1.month.from_now)

      before_return = Event::StatementOfActivity.new(event, start_date_param: "1970-01-01", end_date_param: Date.current)
      return_only = Event::StatementOfActivity.new(event, start_date_param: 1.week.from_now, end_date_param: 2.months.from_now)

      expect([before_return.total_revenue, before_return.total_expense]).to eq([1_000_00, -1_000_00])
      expect([return_only.total_revenue, return_only.total_expense]).to eq([0, 1_000_00])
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
