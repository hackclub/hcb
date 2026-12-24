# frozen_string_literal: true

require "rails_helper"

RSpec.describe CommentPolicy, type: :policy do
  def create_hcb_code_for_event(event)
    disbursement = create(:disbursement, source_event: event)
    disbursement.outgoing_disbursement.local_hcb_code
  end

  describe "#users" do
    context "when commentable responds to :events (HcbCode)" do
      it "includes both direct users and ancestor users" do
        parent_event = create(:event)
        ancestor_user = create(:user)
        create(:organizer_position, event: parent_event, user: ancestor_user)

        child_event = create(:event, parent: parent_event)
        direct_user = create(:user)
        create(:organizer_position, event: child_event, user: direct_user)

        hcb_code = create_hcb_code_for_event(child_event)
        comment = create(:comment, commentable: hcb_code)
        policy = described_class.new(comment, user: direct_user)

        expect(policy.send(:users)).to include(direct_user, ancestor_user)
      end
    end

    context "when commentable is a Ledger::Item" do
      it "includes both direct users and ancestor users of the item's event" do
        parent_event = create(:event)
        ancestor_user = create(:user)
        create(:organizer_position, event: parent_event, user: ancestor_user)

        child_event = create(:event, parent: parent_event)
        direct_user = create(:user)
        create(:organizer_position, event: child_event, user: direct_user)

        item = create(:ledger_item)
        create(:ledger_mapping, :on_primary, ledger: child_event.ledger, ledger_item: item)
        comment = create(:comment, commentable: item)
        policy = described_class.new(comment, user: direct_user)

        expect(policy.send(:users)).to include(direct_user, ancestor_user)
      end

      it "returns no users for an unmapped item" do
        comment = create(:comment, commentable: create(:ledger_item))

        expect(described_class.new(comment, user: create(:user)).send(:users)).to be_empty
      end
    end

    context "when commentable is a Reimbursement::Report" do
      it "includes the report user and event organizers" do
        event = create(:event)
        organizer = create(:user)
        create(:organizer_position, event: event, user: organizer)
        report_user = create(:user)
        report = create(:reimbursement_report, user: report_user, event: event)

        comment = create(:comment, commentable: report)
        policy = described_class.new(comment, user: report_user)

        expect(policy.send(:users)).to include(report_user, organizer)
      end
    end

    context "when commentable is a Payroll::Invoice" do
      it "includes the organization's users but not the contractor being paid" do
        event = create(:event)
        organizer = create(:user)
        create(:organizer_position, event:, user: organizer)
        legal_entity = create(:legal_entity)
        contractor = create(:user)
        create(:legal_entity_user, legal_entity:, user: contractor)
        payee = create(:payee, event:, legal_entity:)
        position = create(:payroll_position, payee:, aasm_state: :onboarded)
        invoice = position.invoices.create!(name: "Hours", amount_cents: 50_00, start_date: position.start_date, end_date: position.start_date)

        comment = create(:comment, commentable: invoice)
        users = described_class.new(comment, user: organizer).send(:users)

        expect(users).to include(organizer)
        expect(users).not_to include(contractor)
      end
    end

    context "when commentable is a Disbursement" do
      it "includes users from both source and destination events, plus their ancestors" do
        source_parent = create(:event)
        source_ancestor_user = create(:user)
        create(:organizer_position, event: source_parent, user: source_ancestor_user)
        source_event = create(:event, parent: source_parent)
        source_user = create(:user)
        create(:organizer_position, event: source_event, user: source_user)

        destination_parent = create(:event)
        destination_ancestor_user = create(:user)
        create(:organizer_position, event: destination_parent, user: destination_ancestor_user)
        destination_event = create(:event, parent: destination_parent)
        destination_user = create(:user)
        create(:organizer_position, event: destination_event, user: destination_user)

        disbursement = create(:disbursement, source_event: source_event, event: destination_event)

        comment = create(:comment, commentable: disbursement)
        policy = described_class.new(comment, user: source_user)

        expect(policy.send(:users)).to include(source_user, destination_user, source_ancestor_user, destination_ancestor_user)
      end
    end

    context "when commentable is an Event" do
      it "returns no users" do
        event = create(:event)
        user = create(:user)
        create(:organizer_position, event: event, user: user)

        comment = create(:comment, commentable: event)
        policy = described_class.new(comment, user: user)

        expect(policy.send(:users)).to be_empty
      end
    end

    context "when commentable falls through to the default branch (AchTransfer)" do
      it "returns the event's users" do
        event = create(:event, :with_positive_balance)
        user = create(:user)
        create(:organizer_position, event: event, user: user)
        ach_transfer = create(:ach_transfer, event: event)

        comment = create(:comment, commentable: ach_transfer)
        policy = described_class.new(comment, user: user)

        expect(policy.send(:users)).to include(user)
      end
    end

    context "when commentable responds to :author" do
      it "includes the author" do
        author = create(:user)
        disbursement = create(:disbursement, requested_by: author)
        hcb_code = disbursement.outgoing_disbursement.local_hcb_code

        comment = create(:comment, commentable: hcb_code)
        policy = described_class.new(comment, user: author)

        expect(policy.send(:users)).to include(author)
      end
    end
  end

  describe "#show?" do
    it "allows organizers of the event to view comments" do
      event = create(:event)
      user = create(:user)
      create(:organizer_position, event: event, user: user)

      hcb_code = create_hcb_code_for_event(event)
      comment = create(:comment, commentable: hcb_code, admin_only: false)
      policy = described_class.new(comment, user: user)

      expect(policy.apply(:show?)).to eq(true)
    end

    context "on a payment" do
      let_it_be(:organizer) { create(:user) }
      let_it_be(:event) { create(:event, :with_positive_balance, organizers: [organizer]) }
      let_it_be(:legal_entity) { create(:legal_entity, :business) }
      let_it_be(:payee) { create(:payee, event:, legal_entity:) }
      let_it_be(:payee_user) { create(:user) }
      let_it_be(:unrelated_user) { create(:user) }
      let_it_be(:payment) { create(:payment, :rejected, payee:) }
      # A wire looks its bank's country up when saved; WebMock clears stubs
      # after each example, so the stub is set here and again below.
      let_it_be(:wire) do
        stub_request(:get, /api\.column\.com\/institutions/).to_return_json(status: 200, body: { country_code: "DE" })
        create(:wire, account_number: "DE89370400440532013000", event:)
      end
      let(:payout_hcb_code) { HcbCode.find_by!(hcb_code: wire.hcb_code) }

      before_all { create(:legal_entity_user, legal_entity:, user: payee_user) }

      before do
        stub_request(:get, /api\.column\.com\/institutions/).to_return_json(status: 200, body: { country_code: "DE" })
        # Per example: the attempt factory stubs `create_transfer!`, which
        # rspec-mocks allows only inside an example.
        create(:payment_attempt, :wire, payment:, payout: wire, aasm_state: "rejected", payout_method: create(:legal_entity_payout_method_wire, details: build(:wire_payout_method_details, account_number: "DE89370400440532013000", bic_code: "DEUTDEDB", recipient_country: :DE, address_city: "Berlin", address_postal_code: "10115", address_state: "Berlin")))
      end

      def payout_comment(admin_only: false)
        Comment.find(create(:comment, commentable: payout_hcb_code, admin_only:).id)
      end

      it "allows the payee and the organization to view comments on the payment" do
        comment = create(:comment, commentable: payment, admin_only: false)

        expect(described_class.new(comment, user: payee_user).apply(:show?)).to eq(true)
        expect(described_class.new(comment, user: organizer).apply(:show?)).to eq(true)
      end

      it "shows comments on the payout hcb_code to the organization but not the payee" do
        comment = payout_comment

        expect(described_class.new(comment, user: organizer).apply(:show?)).to eq(true)
        expect(described_class.new(comment, user: payee_user).apply(:show?)).to eq(false)
      end

      it "hides admin_only comments from the payee" do
        comment = payout_comment(admin_only: true)

        expect(described_class.new(comment, user: payee_user).apply(:show?)).to eq(false)
        expect(Authz.for(payee_user).authorized_scope(Comment.all)).not_to include(comment)
      end

      it "does not allow unrelated users to view comments" do
        expect(described_class.new(payout_comment, user: unrelated_user).apply(:show?)).to eq(false)
        expect(described_class.new(create(:comment, commentable: payment, admin_only: false), user: unrelated_user).apply(:show?)).to eq(false)
      end
    end
  end

  describe "#create?" do
    it "allows organizers to create comments" do
      event = create(:event)
      user = create(:user)
      create(:organizer_position, event: event, user: user)

      hcb_code = create_hcb_code_for_event(event)
      comment = build(:comment, commentable: hcb_code, admin_only: false)
      policy = described_class.new(comment, user: user)

      expect(policy.apply(:create?)).to eq(true)
    end
  end
end
