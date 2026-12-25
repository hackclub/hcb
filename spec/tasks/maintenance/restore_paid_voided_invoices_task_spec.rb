# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::RestorePaidVoidedInvoicesTask do
  before do
    allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
  end

  def voided_invoice(payout: true, raw_pending: true, manually_paid: false)
    invoice = create(:invoice)
    payout_id = InvoicePayout.insert!({ created_at: Time.current, updated_at: Time.current }, returning: :id).first["id"] if payout
    invoice.update_columns(aasm_state: "void_v2", void_v2_at: Time.current, payout_id:, manually_marked_as_paid_at: (Time.current if manually_paid))
    create(:raw_pending_invoice_transaction, invoice_transaction_id: invoice.id.to_s) if raw_pending
    invoice
  end

  it "collects only paid out voided invoices that have a raw pending transaction" do
    paid_out = voided_invoice
    voided_invoice(payout: false)
    voided_invoice(raw_pending: false)
    voided_invoice(manually_paid: true)
    open = voided_invoice
    open.update_column(:aasm_state, "open_v2")

    expect(described_class.collection).to contain_exactly(paid_out)
  end

  it "moves the invoice to paid_v2 and un-cancels its ledger item" do
    invoice = voided_invoice
    invoice.ledger_item.refresh!
    expect(invoice.ledger_item.reload.status).to eq("canceled")

    described_class.process(invoice)

    invoice.reload
    expect(invoice).to be_paid_v2
    expect(invoice.void_v2_at).to be_nil
    expect(invoice.ledger_item.reload.status).not_to eq("canceled")
  end
end
