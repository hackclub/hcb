# frozen_string_literal: true

require "rails_helper"

RSpec.describe StripeCard, type: :model do
  context "without stripe id" do
    let_it_be(:stripe_card) { create(:stripe_card) }

    it "is valid" do
      expect(stripe_card).to be_valid
    end
  end

  context "with stripe id" do
    let_it_be(:stripe_card) { create(:stripe_card, :with_stripe_id) }

    it "is valid" do
      expect(stripe_card).to be_valid
    end
  end

  describe "#freeze!" do
    let_it_be(:stripe_card) { create(:stripe_card, :with_stripe_id, initially_activated: true) }
    let_it_be(:user) { create(:user) }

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

  describe "activities" do
    let_it_be(:cardholder) { create(:user) }
    let_it_be(:manager) { create(:user) }
    let_it_be(:event) { create(:event) }
    let_it_be(:system_user) { create(:user, email: User::SYSTEM_USER_EMAIL) }
    let_it_be(:stripe_card) do
      create(:stripe_card, :with_stripe_id, event:, stripe_cardholder: create(:stripe_cardholder, user: cardholder), initially_activated: true)
    end

    before do
      allow(User).to receive(:system_user).and_return(system_user)
      allow(StripeService::Issuing::Card).to receive(:update)
    end

    around do |example|
      PublicActivity.with_tracking { example.run }
    end

    def sync_status(card, status)
      allow(card).to receive(:sync_from_stripe!) do
        card.stripe_status = status
        card.initially_activated = true if status == "active"
        card
      end
    end

    # Creating users logs `user.create`, so only count card activities
    def card_activity_count
      PublicActivity::Activity.where(trackable_type: "StripeCard").count
    end

    def card_activities(key)
      PublicActivity::Activity.where(trackable: stripe_card, key:)
    end

    it "logs a freeze, crediting whoever froze the card" do
      sync_status(stripe_card, "inactive")

      expect { stripe_card.freeze!(frozen_by: manager) }.to change { card_activity_count }.by(1)

      activity = card_activities("stripe_card.frozen").sole
      expect(activity).to have_attributes(owner: manager, recipient: cardholder, event_id: event.id)
    end

    it "doesn't log freezing a card that's already frozen" do
      stripe_card.update!(stripe_status: "inactive")

      expect { stripe_card.freeze!(frozen_by: manager) }.not_to(change { card_activity_count })
    end

    it "syncs the status it just set, even if the card was fetched from Stripe earlier" do
      stripe_obj = ->(status) { { id: stripe_card.stripe_id, brand: "Visa", exp_month: 2, exp_year: 2030, last4: stripe_card.last4, status:, type: stripe_card.card_type, spending_controls: { spending_limits: [] } } }
      allow(Stripe::Issuing::Card).to receive(:retrieve).and_return(stripe_obj.call("active"), stripe_obj.call("inactive"))
      stripe_card.stripe_obj # e.g. the card page reading shipping details

      stripe_card.freeze!(frozen_by: manager)

      expect(stripe_card.reload).to be_frozen
      expect(card_activities("stripe_card.frozen").sole.owner).to eq(manager)
    end

    it "still freezes the card if logging the activity fails" do
      sync_status(stripe_card, "inactive")
      allow(stripe_card).to receive(:create_activity).and_raise(ActiveRecord::RecordNotFound)

      expect { stripe_card.freeze!(frozen_by: manager) }.not_to raise_error
      expect(stripe_card.reload).to be_frozen
    end

    it "logs an unfreeze, crediting whoever unfroze the card" do
      stripe_card.update!(stripe_status: "inactive")
      sync_status(stripe_card, "active")

      expect { stripe_card.defrost!(defrosted_by: manager) }.to change { card_activity_count }.by(1)

      activity = card_activities("stripe_card.defrosted").sole
      expect(activity).to have_attributes(owner: manager, recipient: cardholder, event_id: event.id)
    end

    it "credits HCB when no one is named" do
      stripe_card.update!(stripe_status: "inactive")
      sync_status(stripe_card, "active")

      stripe_card.defrost!

      expect(card_activities("stripe_card.defrosted").sole.owner).to eq(system_user)
    end

    it "doesn't log the first activation of a physical card as an unfreeze" do
      stripe_card.update!(stripe_status: "inactive", initially_activated: false)
      sync_status(stripe_card, "active")

      expect { stripe_card.defrost!(defrosted_by: cardholder) }.not_to(change { card_activity_count })
    end

    it "doesn't log when the activation flow skips logging" do
      # The activation controllers set `initially_activated` before defrosting,
      # so the card already looks frozen
      stripe_card.update!(stripe_status: "inactive", initially_activated: true)
      sync_status(stripe_card, "active")

      expect { stripe_card.defrost!(defrosted_by: cardholder, log_activity: false) }.not_to(change { card_activity_count })
    end

    it "logs a cancellation, crediting whoever cancelled the card" do
      sync_status(stripe_card, "canceled")

      expect { stripe_card.cancel!(canceled_by: manager) }.to change { card_activity_count }.by(1)

      activity = card_activities("stripe_card.cancelled").sole
      expect(activity).to have_attributes(owner: manager, recipient: cardholder, event_id: event.id)
    end

    it "doesn't log cancelling a card that's already cancelled" do
      stripe_card.update!(stripe_status: "canceled")
      sync_status(stripe_card, "canceled")

      expect { stripe_card.cancel!(canceled_by: manager) }.not_to(change { card_activity_count })
    end

    it "logs a grant card's cancellation once, as the grant's" do
      allow_any_instance_of(CardGrant).to receive(:transfer_money)
      allow_any_instance_of(CardGrant).to receive(:zero!)
      card_grant = create(:card_grant)
      card = card_grant.stripe_card
      allow_any_instance_of(StripeCard).to receive(:sync_from_stripe!) do |c|
        c.stripe_status = "canceled"
        c
      end

      expect { card.cancel!(canceled_by: manager) }.not_to(change { card_activity_count })

      expect(card_grant.reload).to be_canceled
      expect(PublicActivity::Activity.where(trackable_type: %w[CardGrant StripeCard]).sole).to have_attributes(key: "card_grant.cancelled", trackable: card_grant, owner: manager)
    end

    it "cancels a card's grant as whoever cancelled the card" do
      allow_any_instance_of(CardGrant).to receive(:transfer_money)
      allow_any_instance_of(CardGrant).to receive(:zero!)
      card_grant = create(:card_grant)
      card = card_grant.stripe_card
      allow_any_instance_of(StripeCard).to receive(:sync_from_stripe!) do |c|
        c.stripe_status = "canceled"
        c
      end
      expect_any_instance_of(CardGrant).to receive(:cancel!).with(manager, log_activity: true).and_call_original

      card.cancel!(canceled_by: manager)
    end

    it "logs no cancellation when cancelling the card's grant fails" do
      allow_any_instance_of(CardGrant).to receive(:transfer_money)
      card_grant = create(:card_grant)
      card = card_grant.stripe_card
      allow_any_instance_of(StripeCard).to receive(:sync_from_stripe!) do |c|
        c.stripe_status = "canceled"
        c
      end
      allow_any_instance_of(CardGrant).to receive(:cancel!).and_raise(ArgumentError)

      expect {
        expect { card.cancel!(canceled_by: manager) }.to raise_error(ArgumentError)
      }.not_to(change { card_activity_count })
    end

    it "doesn't log a card cancellation when its grant is cancelled" do
      allow_any_instance_of(CardGrant).to receive(:transfer_money)
      allow_any_instance_of(CardGrant).to receive(:zero!)
      card_grant = create(:card_grant)
      allow_any_instance_of(StripeCard).to receive(:sync_from_stripe!) do |c|
        c.stripe_status = "canceled"
        c
      end

      expect { card_grant.cancel!(manager) }.not_to(change { card_activity_count })

      expect(card_grant.stripe_card.reload).to be_canceled
      expect(PublicActivity::Activity.where(trackable_type: %w[CardGrant StripeCard]).sole).to have_attributes(key: "card_grant.cancelled", owner: manager)
    end

    it "doesn't log changes synced from Stripe, even when they cancel the card" do
      stripe_card.update!(
        card_type: "physical",
        stripe_shipping_name: "Riley",
        stripe_shipping_address_line1: "15 Falls Rd",
        stripe_shipping_address_city: "Shelburne",
        stripe_shipping_address_state: "VT",
        stripe_shipping_address_postal_code: "05482",
        stripe_shipping_address_country: "US"
      )
      allow(stripe_card).to receive(:stripe_obj).and_return(
        id: stripe_card.stripe_id, brand: "Visa", exp_month: 2, exp_year: 2030, last4: "9876",
        status: "canceled", type: "physical",
        shipping: {
          status: "returned", name: "Riley",
          address: { line1: "15 Falls Rd", city: "Shelburne", state: "VT", postal_code: "05482", country: "US" }
        },
        spending_controls: { spending_limits: [] }
      )

      expect {
        stripe_card.sync_from_stripe!
        stripe_card.save!
      }.not_to(change { card_activity_count })
      expect(stripe_card.reload).to be_canceled
    end
  end

  describe "#total_spent" do
    let_it_be(:stripe_card) { create(:stripe_card, :with_stripe_id) }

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
