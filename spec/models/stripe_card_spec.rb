# frozen_string_literal: true

require "rails_helper"

RSpec.describe StripeCard, type: :model do
  context "without stripe id" do
    let(:stripe_card) { create(:stripe_card) }

    it "is valid" do
      expect(stripe_card).to be_valid
    end
  end

  context "with stripe id" do
    let(:stripe_card) { create(:stripe_card, :with_stripe_id) }

    it "is valid" do
      expect(stripe_card).to be_valid
    end
  end

  describe "#freeze!" do
    let(:stripe_card) { create(:stripe_card, :with_stripe_id, initially_activated: true) }
    let(:user) { create(:user) }

    before do
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
      allow(StripeService::Issuing::Card).to receive(:update)
      allow(stripe_card).to receive(:sync_from_stripe!) { stripe_card.stripe_status = "inactive" }
    end

    it "records who froze the card" do
      stripe_card.freeze!(frozen_by: user)

      expect(stripe_card.reload.last_frozen_by).to eq(user)
    end

    it "does not overwrite who froze an already frozen card" do
      stripe_card.update!(stripe_status: "inactive", last_frozen_by: User.system_user)

      stripe_card.freeze!(frozen_by: user)

      expect(StripeService::Issuing::Card).not_to have_received(:update)
      expect(stripe_card.reload.last_frozen_by).to eq(User.system_user)
    end
  end

  describe "#defrost!" do
    it "disables one time use on the card grant so it is not immediately re-frozen" do
      allow_any_instance_of(CardGrant).to receive(:transfer_money)
      card_grant = create(:card_grant, one_time_use: true)
      stripe_card = card_grant.stripe_card
      stripe_card.update!(initially_activated: true, stripe_status: "inactive")
      allow(StripeService::Issuing::Card).to receive(:update)
      allow(stripe_card).to receive(:sync_from_stripe!) { stripe_card.stripe_status = "active" }

      stripe_card.defrost!

      expect(card_grant.reload.one_time_use).to be(false)
    end
  end

  describe "#replaceable_for_expiration?" do
    let(:today) { Date.current }
    let(:card) do
      create(:stripe_card, :with_stripe_id, initially_activated: true, stripe_exp_month: today.month, stripe_exp_year: today.year)
    end

    it "is true for an activated card that expires soon" do
      expect(card.replaceable_for_expiration?).to be(true)
    end

    def replace(**attrs)
      create(:stripe_card, :with_stripe_id, event: card.event, stripe_cardholder: card.stripe_cardholder,
                                            replacement_for: card, replacement_reason: "expired", **attrs)
    end

    it "is false once the card has been replaced, even if that replacement was since canceled" do
      replace(stripe_status: "canceled", initially_activated: true)

      expect(card.reload.replaceable_for_expiration?).to be(false)
    end

    it "is false while a replacement is on its way" do
      replace(stripe_status: "inactive")

      expect(card.reload.replaceable_for_expiration?).to be(false)
    end

    it "is true when its replacement was canceled before it was activated, like when it's lost in shipping" do
      replace(stripe_status: "canceled")

      expect(card.reload.replaceable_for_expiration?).to be(true)
    end

    it "is false when a replacement was ordered because the card was lost or stolen" do
      replace(stripe_status: "canceled", replacement_reason: "stolen")

      expect(card.reload.replaceable_for_expiration?).to be(false)
    end
  end

  describe "#canceled_for_expiration?" do
    let(:last_month) { Date.current.prev_month }
    let(:card) do
      create(:stripe_card, :with_stripe_id, initially_activated: true, stripe_status: "canceled",
                                            stripe_exp_month: last_month.month, stripe_exp_year: last_month.year)
    end

    it "is true for a card canceled because it expired" do
      card.update!(cancellation_reason: "expired")

      expect(card.canceled_for_expiration?).to be(true)
    end

    # Like by an admin, a manager, or from the Stripe dashboard
    it "is false for a card canceled after it expired, for another reason" do
      card.update!(canceled_at: Time.current)

      expect(card.canceled_for_expiration?).to be(false)
    end
  end

  describe "#cancel!" do
    let(:card) { create(:stripe_card, :with_stripe_id, initially_activated: true) }

    before do
      allow(StripeService::Issuing::Card).to receive(:update)
      allow(card).to receive(:sync_from_stripe!) { card.tap { card.stripe_status = "canceled" } }
    end

    it "records why the card was canceled, telling Stripe only reasons it knows" do
      card.cancel!(cancellation_reason: :expired)

      expect(StripeService::Issuing::Card).to have_received(:update).with(card.stripe_id, { status: :canceled })
      expect(card.reload).to be_canceled_as_expired
    end

    it "tells Stripe when a card was lost or stolen" do
      card.cancel!(cancellation_reason: "stolen")

      expect(StripeService::Issuing::Card).to have_received(:update).with(card.stripe_id, { status: :canceled, cancellation_reason: "stolen" })
      expect(card.reload).to be_canceled_as_stolen
    end
  end

  describe "#activate!" do
    let(:manager) { create(:user) }
    let(:original) { create(:stripe_card, :with_stripe_id, initially_activated: true) }
    let(:replacement) do
      create(:stripe_card, :with_stripe_id, event: original.event, stripe_cardholder: original.stripe_cardholder,
                                            replacement_for: original, replacement_reason: "damaged", stripe_status: "inactive")
    end

    before do
      allow(StripeService::Issuing::Card).to receive(:update) do |stripe_id, params|
        card = [original, replacement].find { |c| c.stripe_id == stripe_id }
        card.stripe_status = params[:status].to_s
      end
      allow(original).to receive(:sync_from_stripe!) { original }
      allow(replacement).to receive(:sync_from_stripe!) { replacement }
      allow(replacement).to receive(:replacement_for).and_return(original)
    end

    it "cancels the card it replaces and activates" do
      replacement.activate!

      expect(original.reload).to be_canceled
      expect(replacement.reload).to be_active
    end

    it "keeps the replaced card's freeze" do
      original.update!(stripe_status: "inactive", last_frozen_by: manager)

      replacement.activate!

      expect(original.reload).to be_canceled
      expect(replacement.reload).to be_frozen
      expect(replacement.last_frozen_by).to eq(manager)
    end

    it "keeps a freeze when nobody's recorded as having frozen the card" do
      system_user = create(:user, id: User::SYSTEM_USER_ID)
      original.update!(stripe_status: "inactive", last_frozen_by: nil)

      replacement.activate!

      expect(replacement.reload).to be_frozen
      expect(replacement.last_frozen_by).to eq(system_user)
    end

    # Like a physical card ordered to replace a frozen card reported lost or stolen
    it "keeps a freeze recorded on it when it was ordered, after the card it replaces was canceled" do
      original.update!(stripe_status: "canceled")
      replacement.update!(last_frozen_by: manager)

      replacement.activate!

      expect(replacement.reload).to be_frozen
      expect(replacement.last_frozen_by).to eq(manager)
    end

    # Like a virtual replacement, which Stripe makes active from the start, canceling the card it replaces
    it "doesn't cancel or activate again what Stripe already has" do
      replacement.update!(stripe_status: "active", initially_activated: true)
      allow(original).to receive(:sync_from_stripe!) { original.tap { original.stripe_status = "canceled" } }

      replacement.activate!

      expect(original.reload).to be_canceled
      expect(replacement.reload).to be_active
      expect(StripeService::Issuing::Card).not_to have_received(:update)
    end
  end

  it "accepts every replacement reason Stripe sends" do
    expect(StripeCard.replacement_reasons.keys).to include("fulfillment_error")
  end

  describe "#total_spent" do
    let(:stripe_card) { create(:stripe_card, :with_stripe_id) }

    # An approved Stripe authorization as the webhook imports it, with the
    # status Stripe reports for it.
    def authorize(amount_cents:, status:)
      raw_pending_stripe_transaction = create(
        :raw_pending_stripe_transaction, amount_cents:, date_posted: Date.current,
        stripe_transaction: {
          "card"                 => { "id" => stripe_card.stripe_id },
          "approved"             => true,
          "status"               => status,
          "authorization_method" => "online",
          "merchant_data"        => { "name" => "goBILDA", "category" => "bakeries" }
        }
      )
      cpt = PendingTransactionEngine::CanonicalPendingTransactionService::ImportSingle::Stripe.new(raw_pending_stripe_transaction:).run
      PendingEventMappingEngine::Map::Single::Stripe.new(canonical_pending_transaction: cpt).run
      cpt
    end

    def settle(amount_cents:)
      raw_stripe_transaction = create(:raw_stripe_transaction, stripe_card:, stripe_authorization_id: SecureRandom.hex(8))
      create(:canonical_transaction, amount_cents:, transaction_source: raw_stripe_transaction)
    end

    it "counts a charge the merchant captured before it settled, along with pending and settled charges" do
      authorize(amount_cents: -20_00, status: "pending")
      # Stripe closes the authorization on capture; the settled transaction only
      # arrives with the next import.
      authorize(amount_cents: -19_00, status: "closed")
      settle(amount_cents: -5_00)

      expect(stripe_card.total_spent).to eq(44_00)
    end

    it "does not count a declined authorization" do
      authorize(amount_cents: -20_00, status: "pending")
      authorize(amount_cents: -19_00, status: "closed").decline!

      expect(stripe_card.total_spent).to eq(20_00)
    end
  end
end
