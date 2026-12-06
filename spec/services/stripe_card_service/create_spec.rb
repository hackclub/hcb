# frozen_string_literal: true

require "rails_helper"

RSpec.describe StripeCardService::Create do
  let(:user) { create(:user) }
  let(:event) { create(:event) }

  before do
    create(:stripe_cardholder, user:)
    allow(StripeService::Issuing::Card).to receive(:create).and_return(double(id: "ic_new"))
    allow_any_instance_of(StripeCard).to receive(:sync_from_stripe!) do |card|
      card.assign_attributes(stripe_brand: "Visa", stripe_exp_month: 2, stripe_exp_year: 2030, last4: "4242", stripe_status: "active")
      card
    end
  end

  around do |example|
    PublicActivity.with_tracking { example.run }
  end

  def create_card(**args)
    described_class.new(current_user: user, ip_address: "127.0.0.1", event_id: event.id, card_type: "virtual", **args).run
  end

  it "logs who issued the card" do
    card = create_card

    activity = PublicActivity::Activity.find_by!(trackable: card)
    expect(activity).to have_attributes(key: "stripe_card.create", owner: user, recipient: user, event_id: event.id)
  end

  it "doesn't log a card issued for a card grant" do
    allow_any_instance_of(CardGrant).to receive(:transfer_money)
    card_grant = create(:card_grant, event:, user:, stripe_card: nil)

    card = create_card(subledger: card_grant.subledger)

    expect(PublicActivity::Activity.where(trackable: card)).to be_empty
  end
end
