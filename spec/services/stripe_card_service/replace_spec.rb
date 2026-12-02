# frozen_string_literal: true

require "rails_helper"

RSpec.describe StripeCardService::Replace do
  let!(:card) { create(:stripe_card, :with_stripe_id, card_type: "virtual", initially_activated: true) }

  before do
    allow(StripeService::Issuing::Card).to receive(:update)
  end

  it "doesn't cancel a lost or stolen card when its replacement can't be ordered" do
    allow_any_instance_of(StripeCard).to receive(:within_card_limit) { |c| c.errors.add(:base, "rate-limited") }

    expect {
      described_class.new(stripe_card: card, reason: "stolen", ip_address: "127.0.0.1").run
    }.to raise_error(described_class::InvalidReplacementError, /rate-limited/)

    expect(StripeService::Issuing::Card).not_to have_received(:update)
    expect(card.reload).not_to be_canceled
  end
end
