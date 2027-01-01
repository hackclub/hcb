# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payment::ExpireNightlyJob, type: :job do
  let_it_be(:payee) { create(:payee) }

  def run_job
    perform_enqueued_jobs(only: [described_class, Payment::ExpireJob]) { described_class.perform_later }
  end

  def create_payment(state, created_at:)
    create(:payment, state, payee:, created_at:)
  end

  it "expires a payment the recipient never set up, and emails the payee and creator" do
    payment = create_payment(:pending_legal_entity, created_at: 91.days.ago)

    expect { run_job }
      .to have_enqueued_mail(PaymentMailer, :expired_payee).once
      .and have_enqueued_mail(PaymentMailer, :expired_creator).once
    expect(payment.reload).to be_expired
  end

  it "leaves a payment alone before the deadline" do
    payment = create_payment(:pending_legal_entity, created_at: 89.days.ago)

    expect { run_job }.not_to have_enqueued_mail(PaymentMailer, :expired_payee)
    expect(payment.reload).to be_pending_legal_entity
  end

  it "expires a sent payment whose latest attempt failed over 90 days ago" do
    payment = create_payment(:sent, created_at: 100.days.ago)
    create(:payment_attempt, :failed, payment:, created_at: 100.days.ago, failed_at: 91.days.ago)

    run_job

    expect(payment.reload).to be_expired
  end

  it "counts from the failure, not from when the attempt was created" do
    payment = create_payment(:sent, created_at: 200.days.ago)
    create(:payment_attempt, :failed, payment:, created_at: 200.days.ago, failed_at: 5.days.ago)

    run_job

    expect(payment.reload).to be_sent
  end

  it "counts from the latest attempt" do
    payment = create_payment(:sent, created_at: 200.days.ago)
    create(:payment_attempt, :failed, payment:, created_at: 200.days.ago, failed_at: 190.days.ago)
    create(:payment_attempt, :failed, payment:, created_at: 20.days.ago, failed_at: 10.days.ago)

    run_job

    expect(payment.reload).to be_sent
  end

  it "counts from the rejection when an attempt was sent back for tax information" do
    recent = create_payment(:pending_legal_entity, created_at: 200.days.ago)
    create(:payment_attempt, payment: recent, aasm_state: "rejected", created_at: 200.days.ago, updated_at: 5.days.ago)
    old = create_payment(:pending_legal_entity, created_at: 200.days.ago)
    create(:payment_attempt, payment: old, aasm_state: "rejected", created_at: 200.days.ago, updated_at: 91.days.ago)

    run_job

    expect(recent.reload).to be_pending_legal_entity
    expect(old.reload).to be_expired
  end

  it "leaves a sent payment alone while an attempt is in flight" do
    payment = create_payment(:sent, created_at: 200.days.ago)
    create(:payment_attempt, :failed, payment:, created_at: 200.days.ago, failed_at: 190.days.ago)
    create(:payment_attempt, :sent, payment:, created_at: 120.days.ago)

    run_job

    expect(payment.reload).to be_sent
  end

  it "doesn't let an expired payment be retried or canceled" do
    payment = create_payment(:pending_legal_entity, created_at: 91.days.ago)

    run_job
    payment.reload

    expect { payment.retry! }.to raise_error(ArgumentError, /expired/)
    expect(payment.may_mark_canceled?).to be(false)
  end

  it "leaves payments in other states alone" do
    payments = [:under_review, :successful, :rejected, :canceled].index_with { |state| create_payment(state, created_at: 200.days.ago) }

    run_job

    payments.each { |state, payment| expect(payment.reload.aasm_state).to eq(state.to_s) }
  end

  it "doesn't expire a payment that was retried after the job was enqueued" do
    payment = create_payment(:sent, created_at: 200.days.ago)
    create(:payment_attempt, :failed, payment:, created_at: 200.days.ago, failed_at: 100.days.ago)
    stale = Payment.find(payment.id).tap(&:past_expiration?)
    create(:payment_attempt, :sent, payment:)

    expect { Payment::ExpireJob.perform_now(stale) }.not_to have_enqueued_mail(PaymentMailer, :expired_payee)
    expect(payment.reload).to be_sent
  end
end
