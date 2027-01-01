# frozen_string_literal: true

require "rails_helper"

RSpec.describe StripeAuthorizationService::CreateFromWebhook do
  let(:event) { create(:event) }
  let(:stripe_card) { create(:stripe_card, :with_stripe_id, event:) }

  def run_with(trait)
    authorization = build(
      :stripe_authorization,
      trait,
      amount: 100_00,
      pending_request: nil,
      created: Time.current.to_i,
      card: { id: stripe_card.stripe_id }
    )
    allow(StripeService::Issuing::Authorization).to receive(:retrieve).with(authorization.id).and_return(authorization)

    described_class.new(stripe_transaction_id: authorization.id).run
  end

  [:cash_withdrawal, :teller_cash_advance].each do |trait|
    it "alerts admins about an approved #{trait.to_s.humanize(capitalize: false)}" do
      expect { run_with(trait) }.to have_enqueued_mail(AdminMailer, :cash_withdrawal_notification)
    end
  end

  it "doesn't alert admins about other purchases" do
    expect { run_with(:gambling) }.not_to have_enqueued_mail(AdminMailer, :cash_withdrawal_notification)
  end

  describe "receipt push notifications" do
    let(:user) { create(:user) }
    let(:stripe_card) { create(:stripe_card, :with_stripe_id, stripe_cardholder: create(:stripe_cardholder, user:), event:) }

    def run(approved: true)
      authorization = Stripe::Issuing::Authorization.construct_from(
        id: "iauth_123", object: "issuing.authorization", amount: 12_34, approved:, status: approved ? "pending" : "closed",
        created: Time.current.to_i, authorization_method: "online", card: { id: stripe_card.stripe_id },
        merchant_data: { name: "Bakery", category: "bakeries", network_id: "123" },
        pending_request: nil, request_history: [], transactions: []
      )
      allow(StripeService::Issuing::Authorization).to receive(:retrieve).with("iauth_123").and_return(authorization)
      described_class.new(stripe_transaction_id: "iauth_123").run
    end

    it "asks for a receipt with a push notification when the flag is on" do
      Flipper.enable(:receipt_push_notifications, user)

      expect { run }.to have_enqueued_job(CanonicalPendingTransaction::SendReceiptPushNotificationJob).once
    end

    it "sends no push notification when the flag is off" do
      expect { run }.not_to have_enqueued_job(CanonicalPendingTransaction::SendReceiptPushNotificationJob)
    end

    it "sends no push notification when the charge was declined" do
      Flipper.enable(:receipt_push_notifications, user)

      expect { run(approved: false) }.not_to have_enqueued_job(CanonicalPendingTransaction::SendReceiptPushNotificationJob)
    end
  end
end
