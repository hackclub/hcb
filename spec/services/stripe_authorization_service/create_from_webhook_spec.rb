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
end
