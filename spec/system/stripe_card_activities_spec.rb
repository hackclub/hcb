# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Stripe card activities", type: :system do
  let_it_be(:cardholder) { create(:user, full_name: "Casey Cardholder") }
  let_it_be(:manager) { create(:user, full_name: "Morgan Manager") }
  let_it_be(:event) { create(:event, name: "Hack The Seas") }

  before_all do
    create(:user, id: User::SYSTEM_USER_ID, email: User::SYSTEM_USER_EMAIL, full_name: "Hack Club")
    create(:organizer_position, event:, user: cardholder, role: :member)
    create(:organizer_position, event:, user: manager, role: :manager)
  end

  before do
    allow(StripeService::Issuing::Card).to receive(:update)
  end

  def card_ending_in(last4, stripe_status: "active")
    create(:stripe_card, :with_stripe_id, event:, last4:, stripe_status:, initially_activated: true, stripe_cardholder: cardholder.stripe_cardholder || create(:stripe_cardholder, user: cardholder))
  end

  def sync_to(card, status)
    allow(card).to receive(:sync_from_stripe!) do
      card.stripe_status = status
      card
    end
  end

  # `rails_helper` turns tracking off in the spec's thread, so turn it back on
  # while setting up. The app server's threads track by default.
  def track(&)
    PublicActivity.with_tracking(&)
  end

  before do
    track do
      issued = card_ending_in("1111")
      issued.create_activity(key: "stripe_card.create", owner: cardholder, recipient: cardholder, event_id: event.id)

      frozen_by_manager = card_ending_in("2222")
      sync_to(frozen_by_manager, "inactive")
      frozen_by_manager.freeze!(frozen_by: manager)

      frozen_by_hcb = card_ending_in("3333")
      sync_to(frozen_by_hcb, "inactive")
      frozen_by_hcb.freeze!

      unfrozen = card_ending_in("4444", stripe_status: "inactive")
      sync_to(unfrozen, "active")
      unfrozen.defrost!(defrosted_by: cardholder)

      cancelled = card_ending_in("5555")
      sync_to(cancelled, "canceled")
      cancelled.cancel!(canceled_by: manager)
    end
  end

  it "tells the cardholder what happened to their cards in their feed" do
    sign_in(cardholder)
    visit my_activities_path

    expect(page).to have_text("You issued a virtual card ending in 1111 on Hack The Seas")
    expect(page).to have_text("Morgan Manager froze your card ending in 2222 on Hack The Seas")
    expect(page).to have_text("HCB froze your card ending in 3333 on Hack The Seas")
    expect(page).to have_text("You unfroze your card ending in 4444 on Hack The Seas")
    expect(page).to have_text("Morgan Manager canceled your card ending in 5555 on Hack The Seas")
  end

  it "shows the same activities in the organization's audit log" do
    sign_in(manager)
    visit edit_event_path(event, tab: "audit_log")

    expect(page).to have_text("Casey Cardholder issued a virtual card ending in 1111 on Hack The Seas")
    expect(page).to have_text("You froze Casey Cardholder's card ending in 2222 on Hack The Seas")
    expect(page).to have_text("HCB froze Casey Cardholder's card ending in 3333 on Hack The Seas")
    expect(page).to have_text("Casey Cardholder unfroze their card ending in 4444 on Hack The Seas")
    expect(page).to have_text("You canceled Casey Cardholder's card ending in 5555 on Hack The Seas")
  end

  it "lists them in the organization's recent activity" do
    sign_in(manager)
    visit event_path(event)

    recent_activity = find("turbo-frame#recent_activity")
    expect(recent_activity).to have_text("Casey Cardholder issued a virtual card ending in 1111")
    expect(recent_activity).to have_text("You canceled Casey Cardholder's card ending in 5555")
  end

  it "credits a freeze from the card page to the manager who clicked it" do
    card = card_ending_in("6666")
    allow_any_instance_of(StripeCard).to receive(:sync_from_stripe!) do |c|
      c.stripe_status = "inactive"
      c
    end

    sign_in(manager)
    visit stripe_card_path(card)
    click_on "Freeze", match: :first
    expect(page).to have_text("Card frozen")

    visit edit_event_path(event, tab: "audit_log")
    expect(page).to have_text("You froze Casey Cardholder's card ending in 6666 on Hack The Seas")
  end
end
