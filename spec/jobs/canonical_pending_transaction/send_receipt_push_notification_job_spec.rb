# frozen_string_literal: true

require "rails_helper"

RSpec.describe CanonicalPendingTransaction::SendReceiptPushNotificationJob do
  let(:user) { create(:user) }
  let(:event) { create(:event) }
  let(:cpt) do
    stripe_card = create(:stripe_card, :with_stripe_id, stripe_cardholder: create(:stripe_cardholder, user:), event:)
    raw_pending_stripe_transaction = create(:raw_pending_stripe_transaction, stripe_card:, amount_cents: -12_34)
    create(:canonical_pending_transaction, raw_pending_stripe_transaction:, amount_cents: -12_34, memo: "Bakery", event:)
  end
  let!(:push_tokens) { %w[phone tablet].map { |device| User::PushToken.create!(user:, token: "ExponentPushToken[#{device}]") } }

  before { cpt.ledger_item.update_columns(receipt_required: true, receipt_count: 0) }

  it "notifies each of the cardholder's devices, with the transaction to open" do
    User::PushToken.create!(user: create(:user), token: "ExponentPushToken[stranger]")

    expect { described_class.perform_now(cpt) }.to have_enqueued_job(User::PushToken::DeliverJob).twice

    push_tokens.each do |push_token|
      expect(User::PushToken::DeliverJob).to have_been_enqueued.with(
        push_token,
        user:,
        message: a_hash_including(title: "$12.34 at Bakery", data: { type: "missing_receipt", transaction_id: cpt.local_hcb_code.public_id })
      )
    end
  end

  it "sends nothing when no receipt is needed" do
    cpt.ledger_item.update_columns(receipt_required: false)

    expect { described_class.perform_now(cpt) }.not_to have_enqueued_job(User::PushToken::DeliverJob)
  end

  it "sends nothing when the cardholder turned off charge notifications" do
    user.update!(charge_notifications: :nothing)

    expect { described_class.perform_now(cpt) }.not_to have_enqueued_job(User::PushToken::DeliverJob)
  end
end
