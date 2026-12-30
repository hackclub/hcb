# frozen_string_literal: true

require "rails_helper"

RSpec.describe Metric::User::ContractorsPaid do
  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event) }

  def payment(payee:, amount_cents: 10_000, state: :successful, at: Time.zone.local(Metric.year, 6, 1), creator: user, attempt: :sent)
    create(:payment, payee:, creator:, amount_cents:).tap do |p|
      p.update_columns(aasm_state: state, sent_at: at, successful_at: (at if state == :successful))
      create(:payment_attempt, attempt, payment: p) if attempt
    end
  end

  def approved_invoice(position, submitted_at:, approved_at:, reviewed_by: user)
    position.invoices.create!(name: "Hours", amount_cents: 1_000, start_date: position.start_date, end_date: position.start_date).tap do |invoice|
      invoice.update_columns(aasm_state: "approved", created_at: submitted_at, approved_at:, reviewed_by_id: reviewed_by.id)
    end
  end

  it "counts what they paid, who they paid, and how fast they approved invoices" do
    alice = create(:payee, event:)
    bob = create(:payee, event:)
    payment(payee: alice, amount_cents: 30_000)
    payment(payee: alice, amount_cents: 20_000, state: :sent)
    payment(payee: bob, amount_cents: 10_000)
    payment(payee: bob, amount_cents: 99_000, at: Time.zone.local(Metric.year - 1, 6, 1)) # last year
    payment(payee: bob, amount_cents: 99_000, creator: create(:user)) # someone else sent it
    payment(payee: bob, amount_cents: 99_000, state: :sent, attempt: :failed) # bounced

    position = create(:payroll_position, payee: alice, aasm_state: :onboarded)
    june = Time.zone.local(Metric.year, 6, 1, 9)
    approved_invoice(position, submitted_at: june, approved_at: june + 1.hour)
    approved_invoice(position, submitted_at: june, approved_at: june + 3.hours)
    approved_invoice(position, submitted_at: june, approved_at: june + 5.hours)

    expect(described_class.new(subject: user).calculate).to eq(
      amount: 60_000,
      paymentCount: 3,
      recipientCount: 2,
      invoiceCount: 3,
      medianApprovalSeconds: 3.hours.to_i
    )
  end

  # A payee belongs to one organization, so the same contractor paid by two of
  # the user's organizations is two payees but one person.
  it "counts a contractor paid by two organizations once" do
    legal_entity = create(:legal_entity)
    payment(payee: create(:payee, event:, legal_entity:))
    payment(payee: create(:payee, event: create(:event), legal_entity:))

    expect(described_class.new(subject: user).calculate[:recipientCount]).to eq(1)
  end

  it "reports nothing for someone who didn't run payroll" do
    expect(described_class.new(subject: user).calculate).to eq(amount: 0, paymentCount: 0, recipientCount: 0, invoiceCount: 0, medianApprovalSeconds: nil)
  end

  # A manager can upload an invoice on a contractor's behalf, which approves it
  # in the same request. That's still an approval, but not a review.
  it "leaves invoices uploaded on a contractor's behalf out of the approval time" do
    position = create(:payroll_position, payee: create(:payee, event:), aasm_state: :onboarded)
    june = Time.zone.local(Metric.year, 6, 1, 9)
    approved_invoice(position, submitted_at: june, approved_at: june + 2.hours)
    on_behalf = approved_invoice(position, submitted_at: june, approved_at: june)
    Receipt.create!(receiptable: on_behalf, user:, upload_method: :contractor_invoice,
                    file: { io: file_fixture("receipt.png").open, filename: "receipt.png" })

    expect(described_class.new(subject: user).calculate).to include(invoiceCount: 2, medianApprovalSeconds: 2.hours.to_i)
  end

  it "still times an invoice the reviewer added a file of their own to" do
    position = create(:payroll_position, payee: create(:payee, event:), aasm_state: :onboarded)
    june = Time.zone.local(Metric.year, 6, 1, 9)
    invoice = approved_invoice(position, submitted_at: june, approved_at: june + 2.hours)
    Receipt.create!(receiptable: invoice, user:, upload_method: :payroll_invoice_page,
                    file: { io: file_fixture("receipt.png").open, filename: "receipt.png" })

    expect(described_class.new(subject: user).calculate).to include(invoiceCount: 1, medianApprovalSeconds: 2.hours.to_i)
  end
end
