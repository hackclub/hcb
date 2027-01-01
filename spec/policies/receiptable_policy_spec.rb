# frozen_string_literal: true

require "rails_helper"

RSpec.describe ReceiptablePolicy, type: :policy do
  describe "#upload?" do
    context "when the record is a Ledger::Item" do
      let_it_be(:ledger_item) { create(:ledger_item, :with_primary_ledger) }
      let(:event) { ledger_item.primary_ledger.event }

      it "authorizes a member of the item's primary ledger event" do
        organizer_position = create(:organizer_position, event:)

        expect(described_class.new(ledger_item, user: organizer_position.user).apply(:upload?)).to be(true)
      end

      it "does not authorize a reader of the item's primary ledger event" do
        organizer_position = create(:organizer_position, event:, role: :reader)

        expect(described_class.new(ledger_item, user: organizer_position.user).apply(:upload?)).to be_falsey
      end

      it "does not authorize an unrelated user" do
        expect(described_class.new(ledger_item, user: create(:user)).apply(:upload?)).to be_falsey
      end

      it "does not authorize a member of another event" do
        organizer_position = create(:organizer_position, event: create(:event))

        expect(described_class.new(ledger_item, user: organizer_position.user).apply(:upload?)).to be_falsey
      end

      it "does not authorize a signed out user" do
        expect(described_class.new(ledger_item, user: nil).apply(:upload?)).to be_falsey
      end

      it "authorizes a member of a card grant's event for an item on the grant's ledger" do
        card_grant = create(:card_grant, event: create(:event, :with_positive_balance))
        grant_item = create(:ledger_item)
        create(:ledger_mapping, :on_primary, ledger: card_grant.ledger, ledger_item: grant_item)
        organizer_position = create(:organizer_position, event: card_grant.event)

        expect(described_class.new(grant_item, user: organizer_position.user).apply(:upload?)).to be(true)
      end

      it "does not raise for an unmapped item with no primary ledger" do
        unmapped_item = create(:ledger_item)

        expect { described_class.new(unmapped_item, user: create(:user)).apply(:upload?) }.not_to raise_error
        expect(described_class.new(unmapped_item, user: create(:user)).apply(:upload?)).to be_falsey
      end
    end

    # A transaction's receipts are attached to its ledger item (#14106), so the
    # item has to grant exactly what its HCB code grants.
    context "when the record is a Ledger::Item with an HCB code" do
      include_context "card locking charges"

      # One charge for the group: the examples only ask the policy about it.
      let_it_be(:user) { create(:user) }
      let_it_be(:event) { create(:event, plan_type: Event::Plan::Standard) }
      let_it_be(:charge) do
        # As the shared context's `before` does, but in time for this charge.
        Flipper.enable(:card_locking_enabled_on_07_17_2026, user)
        charge = create_settled_card_charge(user:, settled_at: 3.days.ago)
        # The Stripe payload the factory builds names the cardholder by database
        # id; HcbCodePolicy#user_made_purchase? resolves them by Stripe id.
        raw_stripe_transaction = charge.hcb_code.ct.transaction_source
        raw_stripe_transaction.update!(stripe_transaction: raw_stripe_transaction.stripe_transaction.merge("cardholder" => user.stripe_cardholder.stripe_id))
        charge.reload
      end

      it "authorizes the cardholder, who need not be a member of the organization" do
        expect(described_class.new(charge, user: user).apply(:upload?)).to be(true)
        expect(described_class.new(charge.hcb_code, user: user).apply(:upload?)).to be(true)
      end

      it "authorizes a member of an event the HCB code is on" do
        organizer_position = create(:organizer_position, event:)

        expect(described_class.new(charge, user: organizer_position.user).apply(:upload?)).to be(true)
      end

      it "does not authorize a reader of the event the HCB code is on" do
        organizer_position = create(:organizer_position, event:, role: :reader)

        expect(described_class.new(charge, user: organizer_position.user).apply(:upload?)).to be_falsey
      end

      it "does not authorize an unrelated user" do
        expect(described_class.new(charge, user: create(:user)).apply(:upload?)).to be_falsey
      end

      it "does not authorize a member of another event" do
        organizer_position = create(:organizer_position, event: create(:event))

        expect(described_class.new(charge, user: organizer_position.user).apply(:upload?)).to be_falsey
      end

      it "does not authorize a signed out user" do
        expect(described_class.new(charge, user: nil).apply(:upload?)).to be_falsey
      end
    end

    context "when the record is a reimbursement expense" do
      let(:expense) { create(:reimbursement_expense) }
      let(:report) { expense.report }
      let(:manager) { create(:organizer_position, event: report.event, role: :manager).user }

      %i[upload? link?].each do |rule|
        it "authorizes #{rule} for the creator and managers only until the report is submitted" do
          expect(described_class.new(expense, user: report.user).apply(rule)).to be(true)
          expect(described_class.new(expense, user: manager).apply(rule)).to be(true)

          report.update!(aasm_state: "submitted")

          expect(described_class.new(expense, user: report.user).apply(rule)).to be(false)
          expect(described_class.new(expense, user: manager).apply(rule)).to be(false)
          expect(described_class.new(expense, user: create(:user, :make_admin)).apply(rule)).to be(true)
        end
      end
    end

    context "when the record is a contractor's invoice" do
      let(:event) { create(:event) }
      let(:legal_entity) { create(:legal_entity) }
      let(:position) { create(:payroll_position, payee: create(:payee, event:, legal_entity:), aasm_state: :onboarded) }
      let(:invoice) { position.invoices.create!(name: "Hours", amount_cents: 50_00, start_date: position.start_date, end_date: position.start_date) }
      let(:contractor) { create(:legal_entity_user, legal_entity:, user: create(:user)).user }
      let(:member) { create(:organizer_position, event:, role: :member).user }
      let(:reader) { create(:organizer_position, event:, role: :reader).user }

      it "authorizes the contractor and the organization's members while it awaits review" do
        [contractor, member].each do |user|
          expect(described_class.new(invoice, user:).apply(:upload?)).to be(true)
        end
        [reader, create(:user), nil].each do |user|
          expect(described_class.new(invoice, user:).apply(:upload?)).to be_falsey
        end
      end

      # Approving copies the files to the payment, so a later one would be left behind.
      %w[approved rejected canceled].each do |state|
        it "authorizes only admins once it is #{state}" do
          invoice.update_columns(aasm_state: state)

          expect(described_class.new(invoice, user: contractor).apply(:upload?)).to be(false)
          expect(described_class.new(invoice, user: member).apply(:upload?)).to be(false)
          expect(described_class.new(invoice, user: create(:user, :make_admin)).apply(:upload?)).to be(true)
        end
      end
    end

    context "when the record is nil" do
      it "does not raise and is not authorized" do
        expect { described_class.new(nil, user: create(:user)).apply(:upload?) }.not_to raise_error
        expect(described_class.new(nil, user: create(:user)).apply(:upload?)).to be_falsey
      end
    end
  end

  describe "#link_modal?" do
    it "does not raise when the record is nil" do
      expect { described_class.new(nil, user: create(:user)).apply(:link_modal?) }.not_to raise_error
    end
  end
end
