# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminReviewHelper, type: :helper do
  describe "#admin_process_state_badge" do
    # Built, not created: the badge only reads the record's state.
    [
      [Wire.new(aasm_state: "pending"), "Pending review", "bg-pending"],
      [Wire.new(aasm_state: "rejected"), "Rejected", "bg-error"],
      [Wire.new(aasm_state: "failed"), "Failed", "bg-error"],
      [Wire.new(aasm_state: "approved"), "Approved", "bg-muted"],
      [AchTransfer.new(aasm_state: "deposited"), "Deposited", "bg-muted"],
      [IncreaseCheck.new(aasm_state: "pending"), "Pending review", "bg-pending"],
      [PaypalTransfer.new(aasm_state: "failed"), "Failed", "bg-error"],
    ].each do |record, label, color|
      it "labels a #{record.aasm_state} #{record.class.name} #{label.inspect}" do
        badge = Capybara.string(helper.admin_process_state_badge(record))

        expect(badge).to have_css("span.admin-status.#{color}", text: label, exact_text: true)
      end
    end

    it "names a disbursement's state like the disbursements table" do
      disbursement = Disbursement.new(aasm_state: "reviewing")

      badge = Capybara.string(helper.admin_process_state_badge(disbursement))

      expect(badge).to have_css("span.admin-status.bg-pending", text: "Reviewing", exact_text: true)
    end

    it "uses an invoice's own state text and colour" do
      invoice = Invoice.new(aasm_state: "void_v2", due_date: 1.week.from_now)

      badge = Capybara.string(helper.admin_process_state_badge(invoice))

      expect(badge).to have_css("span.admin-status.bg-error", text: "Voided", exact_text: true)
    end
  end

  describe "#admin_invoice_approver" do
    let(:manager) { User.new(full_name: "Manager") }

    def payout_paying(invoice)
      transfer = AchTransfer.new
      allow(transfer).to receive(:payment).and_return(invoice && Payment.new(payroll_invoice: invoice))
      transfer
    end

    it "returns the manager who approved the invoice the payout pays" do
      invoice = Payroll::Invoice.new(aasm_state: "approved", reviewed_by: manager)

      expect(helper.admin_invoice_approver(payout_paying(invoice))).to eq(manager)
    end

    it "returns nil when the invoice isn't approved" do
      invoice = Payroll::Invoice.new(aasm_state: "rejected", reviewed_by: manager)

      expect(helper.admin_invoice_approver(payout_paying(invoice))).to be_nil
    end

    it "returns nil when the payout pays no invoice" do
      expect(helper.admin_invoice_approver(payout_paying(nil))).to be_nil
      expect(helper.admin_invoice_approver(AchTransfer.new)).to be_nil
    end
  end

  describe "#admin_recipient_address" do
    it "joins the address parts that are present" do
      wire = Wire.new(address_line1: "123 Main St", address_line2: "", address_city: "Berlin", address_state: "Berlin", address_postal_code: "10115", recipient_country: :DE)

      expect(helper.admin_recipient_address(wire)).to eq("123 Main St, Berlin, Berlin, 10115, DE")
    end
  end
end
