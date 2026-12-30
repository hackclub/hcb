# frozen_string_literal: true

require "rails_helper"

RSpec.describe ReceiptPolicy, type: :policy do
  describe "#destroy?" do
    context "when the receipt is on a Ledger::Item" do
      let_it_be(:ledger_item) { create(:ledger_item, :with_primary_ledger) }
      let(:event) { ledger_item.primary_ledger.event }
      let(:receipt) { Receipt.new(receiptable: ledger_item, user: create(:user), upload_method: :api) }

      it "authorizes a member of the item's primary ledger event" do
        organizer_position = create(:organizer_position, event:)

        expect(described_class.new(receipt, user: organizer_position.user).apply(:destroy?)).to be(true)
      end

      it "does not authorize an unrelated user" do
        expect(described_class.new(receipt, user: create(:user)).apply(:destroy?)).to be(false)
      end

      it "does not raise for an unmapped item with no primary ledger" do
        unmapped_receipt = Receipt.new(receiptable: create(:ledger_item), user: create(:user), upload_method: :api)

        expect { described_class.new(unmapped_receipt, user: create(:user)).apply(:destroy?) }.not_to raise_error
        expect(described_class.new(unmapped_receipt, user: create(:user)).apply(:destroy?)).to be(false)
      end
    end
  end

  context "when the receipt is in the receipt bin" do
    %i[link? destroy? reverse?].each do |rule|
      it "allows only its uploader to #{rule.to_s.delete_suffix("?")} it" do
        uploader = create(:user)
        receipt = Receipt.new(user: uploader)

        expect(described_class.new(receipt, user: uploader).apply(rule)).to be(true)
        expect(described_class.new(receipt, user: create(:user)).apply(rule)).to be(false)
        expect(described_class.new(receipt, user: nil).apply(rule)).to be(false)
      end

      it "doesn't let a signed-out person #{rule.to_s.delete_suffix("?")} one uploaded anonymously" do
        expect(described_class.new(Receipt.new(user: nil), user: nil).apply(rule)).to be(false)
      end
    end
  end

  context "when the receipt is on a reimbursement expense" do
    let(:report) { create(:reimbursement_report) }
    let(:creator) { report.user }
    let(:manager) { create(:organizer_position, event: report.event, role: :manager).user }
    let(:member) { create(:organizer_position, event: report.event, role: :member).user }

    def allowed?(rule, user, type: "Reimbursement::Expense")
      expense = create(:reimbursement_expense, report:, type:)
      described_class.new(Receipt.new(receiptable: expense, user: creator), user:).apply(rule)
    end

    ["Reimbursement::Expense", "Reimbursement::Expense::Mileage", "Reimbursement::Expense::Fee"].each do |type|
      it "lets only the report's creator and managers delete it from a draft (#{type})" do
        expect(allowed?(:destroy?, creator, type:)).to be(true)
        expect(allowed?(:destroy?, manager, type:)).to be(true)
        expect(allowed?(:destroy?, member, type:)).to be(false)
      end
    end

    it "lets the creator move it back to their Receipt Bin from a draft" do
      expect(allowed?(:reverse?, creator)).to be(true)
    end

    %w[submitted reimbursement_requested reimbursement_approved reimbursed].each do |state|
      it "freezes it once the report is #{state}" do
        report.update!(aasm_state: state)

        expect(allowed?(:destroy?, creator)).to be(false)
        expect(allowed?(:destroy?, manager)).to be(false)
        expect(allowed?(:reverse?, creator)).to be(false)
        expect(allowed?(:destroy?, create(:user, :make_admin))).to be(true)
      end
    end
  end

  context "when the receipt is on a contractor's invoice" do
    let(:event) { create(:event) }
    let(:legal_entity) { create(:legal_entity) }
    let(:position) { create(:payroll_position, payee: create(:payee, event:, legal_entity:), aasm_state: :onboarded) }
    let(:invoice) { position.invoices.create!(name: "Hours", amount_cents: 50_00, start_date: position.start_date, end_date: position.start_date) }
    let(:contractor) { create(:legal_entity_user, legal_entity:, user: create(:user)).user }
    let(:member) { create(:organizer_position, event:, role: :member).user }
    let(:reader) { create(:organizer_position, event:, role: :reader).user }
    let(:receipt) { Receipt.new(receiptable: invoice, user: contractor) }

    def allowed?(rule, user) = described_class.new(receipt, user:).apply(rule)

    it "lets the organization's members delete it while the invoice awaits review" do
      expect(allowed?(:destroy?, member)).to be(true)
      expect(allowed?(:destroy?, reader)).to be(false)
      expect(allowed?(:destroy?, contractor)).to be(false)
    end

    %w[approved rejected canceled].each do |state|
      it "freezes it once the invoice is #{state}" do
        invoice.update_columns(aasm_state: state)

        expect(allowed?(:destroy?, member)).to be(false)
        expect(allowed?(:reverse?, contractor)).to be(false)
        expect(allowed?(:destroy?, create(:user, :make_admin))).to be(true)
      end
    end
  end
end
