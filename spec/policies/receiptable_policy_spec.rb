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

      it "does not authorize an unrelated user" do
        expect(described_class.new(ledger_item, user: create(:user)).apply(:upload?)).to be_falsey
      end

      it "does not authorize a reader of the item's primary ledger event" do
        organizer_position = create(:organizer_position, event:, role: :reader)

        expect(described_class.new(ledger_item, user: organizer_position.user).apply(:upload?)).to be_falsey
      end

      it "does not authorize a member of some other organization" do
        organizer_position = create(:organizer_position, event: create(:event), role: :manager)

        expect(described_class.new(ledger_item, user: organizer_position.user).apply(:upload?)).to be_falsey
      end

      it "does not authorize a reader who is a member of some other organization" do
        user = create(:organizer_position, event:, role: :reader).user
        create(:organizer_position, event: create(:event), user:, role: :manager)

        expect(described_class.new(ledger_item, user: user).apply(:upload?)).to be_falsey
      end

      it "does not authorize a signed out visitor", :aggregate_failures do
        expect(described_class.new(ledger_item, user: nil).apply(:upload?)).to be_falsey
        expect(described_class.new(ledger_item, user: nil).apply(:link_modal?)).to be_falsey
      end

      it "authorizes admins, and lets auditors open the link modal only", :aggregate_failures do
        expect(described_class.new(ledger_item, user: create(:user, :make_admin)).apply(:upload?)).to be(true)

        auditor = create(:user, :make_auditor)
        expect(described_class.new(ledger_item, user: auditor).apply(:upload?)).to be_falsey
        expect(described_class.new(ledger_item, user: auditor).apply(:mark_no_or_lost?)).to be_falsey
        expect(described_class.new(ledger_item, user: auditor).apply(:link_modal?)).to be(true)
      end

      # `ledger_items.author_id` is whoever requested the transfer, deposited
      # the check and so on. Only a card charge's author (its cardholder) may
      # upload without holding a position.
      it "does not authorize the author of an item that isn't their card charge", :aggregate_failures do
        author = create(:user)
        create(:stripe_cardholder, user: author)
        ledger_item.update!(author:)

        expect(described_class.new(ledger_item, user: author).apply(:upload?)).to be_falsey

        ledger_item.update!(linked_object_type: "AchTransfer")
        expect(described_class.new(ledger_item, user: author).apply(:upload?)).to be_falsey
      end

      context "in a sub-organization" do
        let(:parent) { create(:event) }

        before { event.update!(parent:) }

        it "authorizes a manager of the parent organization" do
          organizer_position = create(:organizer_position, event: parent, role: :manager)

          expect(described_class.new(ledger_item.reload, user: organizer_position.user).apply(:upload?)).to be(true)
        end

        it "does not authorize a member of the parent organization" do
          organizer_position = create(:organizer_position, event: parent, role: :member)

          expect(described_class.new(ledger_item.reload, user: organizer_position.user).apply(:upload?)).to be_falsey
        end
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

      it "does not authorize an unrelated user" do
        expect(described_class.new(charge, user: create(:user)).apply(:upload?)).to be_falsey
      end

      it "authorizes a member through the HCB code as well as through the item", :aggregate_failures do
        member = create(:organizer_position, event:, role: :member).user
        reader = create(:organizer_position, event:, role: :reader).user

        expect(described_class.new(charge.hcb_code, user: member).apply(:upload?)).to be(true)
        expect(described_class.new(charge.hcb_code, user: reader).apply(:upload?)).to be_falsey
        expect(described_class.new(charge, user: reader).apply(:upload?)).to be_falsey
      end

      # Someone with a card of their own, and charges of their own elsewhere,
      # is still nobody on this charge.
      it "does not authorize another cardholder", :aggregate_failures do
        other_cardholder = create(:stripe_cardholder).user
        create_settled_card_charge(user: other_cardholder, settled_at: 3.days.ago, charge_event: create(:event))

        expect(described_class.new(charge, user: other_cardholder).apply(:upload?)).to be_falsey
        expect(described_class.new(charge.hcb_code, user: other_cardholder).apply(:upload?)).to be_falsey
        expect(HcbCodePolicy.new(charge.hcb_code, user: other_cardholder).apply(:user_made_purchase?)).to be(false)
        expect(HcbCodePolicy.new(charge.hcb_code, user: other_cardholder).apply(:attach_receipt?)).to be_falsey
      end

      it "does not authorize a signed out visitor", :aggregate_failures do
        expect(described_class.new(charge, user: nil).apply(:upload?)).to be_falsey
        expect(described_class.new(charge.hcb_code, user: nil).apply(:upload?)).to be_falsey
        expect(described_class.new(charge, user: nil).apply(:mark_no_or_lost?)).to be_falsey
        expect(described_class.new(charge, user: nil).apply(:link_modal?)).to be_falsey
      end

      # Who made the purchase is the HCB code's call.
      it "does not authorize the item's author unless the HCB code names them the purchaser", :aggregate_failures do
        author = create(:user)
        charge.update_column(:author_id, author.id)

        expect(HcbCodePolicy.new(charge.hcb_code, user: author).apply(:user_made_purchase?)).to be(false)
        expect(described_class.new(charge, user: author).apply(:upload?)).to be_falsey
      end
    end

    context "when the record is a Ledger::Item on a card grant's ledger with no HCB code" do
      let(:card_grant) { create(:card_grant) }
      let(:ledger_item) do
        create(:ledger_item).tap { |item| create(:ledger_mapping, :on_primary, ledger: card_grant.ledger, ledger_item: item) }
      end

      before { allow_any_instance_of(CardGrant).to receive(:transfer_money) }

      it "does not authorize readers of the grant's organization, the grantee or strangers", :aggregate_failures do
        reader = create(:organizer_position, event: card_grant.event, role: :reader).user

        expect(described_class.new(ledger_item, user: reader).apply(:upload?)).to be_falsey
        expect(described_class.new(ledger_item, user: card_grant.user).apply(:upload?)).to be_falsey
        expect(described_class.new(ledger_item, user: create(:user)).apply(:upload?)).to be_falsey
        expect(described_class.new(ledger_item, user: nil).apply(:upload?)).to be_falsey
      end

      it "authorizes members of the grant's organization and admins", :aggregate_failures do
        member = create(:organizer_position, event: card_grant.event, role: :member).user

        expect(described_class.new(ledger_item, user: member).apply(:upload?)).to be(true)
        expect(described_class.new(ledger_item, user: create(:user, :make_admin)).apply(:upload?)).to be(true)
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
