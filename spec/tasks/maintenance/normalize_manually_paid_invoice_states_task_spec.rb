# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::NormalizeManuallyPaidInvoiceStatesTask do
  before do
    allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
  end

  def invoice_in(state, manually_paid: true)
    invoice = create(:invoice)
    invoice.update_columns(aasm_state: state, manually_marked_as_paid_at: (Time.current if manually_paid))
    invoice
  end

  it "collects only manually paid invoices that aren't paid_v2" do
    deposited = invoice_in("deposited_v2")
    voided = invoice_in("void_v2")
    invoice_in("paid_v2")
    invoice_in("void_v2", manually_paid: false)

    expect(described_class.collection).to contain_exactly(deposited, voided)
  end

  it "moves a voided invoice to paid_v2 and un-cancels its ledger item" do
    invoice = invoice_in("void_v2")
    invoice.update_column(:void_v2_at, Time.current)
    invoice.ledger_item.refresh!
    expect(invoice.ledger_item.reload.status).to eq("canceled")

    described_class.process(invoice)

    invoice.reload
    expect(invoice).to be_paid_v2
    expect(invoice.void_v2_at).to be_nil
    expect(invoice.ledger_item.reload.status).not_to eq("canceled")
    expect(Invoice.unpaid).not_to include(invoice)
  end
end
