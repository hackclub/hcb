# frozen_string_literal: true

require "rails_helper"

# Allowing a merchant across an organization changes what every one of its card
# grants can be spent on, so it takes a manager, like the card grant settings.
RSpec.describe "Allowing a merchant across an organization", type: :request do
  let(:event) do
    create(:event).tap { |event| create(:canonical_pending_transaction, amount_cents: 100_00, event:, fronted: true) }
  end
  let(:stripe_card) { create(:stripe_card, :with_stripe_id, event:) }
  let!(:card_grant) { create(:card_grant, event:, stripe_card:, amount_cents: 10_00, merchant_lock: ["other"]) }
  let(:setting) { event.reload.card_grant_setting }
  let(:user) { create(:user) }

  before do
    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(create(:user_session, user:, expiration_at: 1.hour.from_now))
  end

  def permit_merchant = post(permit_merchant_event_path(event), params: { merchant: "declined" })

  # A charge on the grant's card that HCB declined because of the merchant.
  def declined_charge
    raw = build(:raw_pending_stripe_transaction, stripe_merchant_category_code: "5462", amount_cents: -5_00, date_posted: Date.current, stripe_card:)
    raw.stripe_transaction["merchant_data"]["network_id"] = "declined"
    raw.stripe_transaction["metadata"] = { "declined_reason" => "merchant_not_allowed" }
    raw.save!

    PendingTransactionEngine::CanonicalPendingTransactionService::ImportSingle::Stripe.new(raw_pending_stripe_transaction: raw).run.tap do |cpt|
      PendingEventMappingEngine::Map::Single::Stripe.new(canonical_pending_transaction: cpt).run
      cpt.decline!
    end
  end

  def menu_links = Nokogiri::HTML5(response.body).css("a[href*='/permit_merchant']").map { |link| link.text.squish }

  shared_examples "can allow a merchant" do
    it "adds the merchant to the organization's allowed merchants" do
      permit_merchant

      expect(flash[:success]).to eq("Merchant successfully permitted.")
      expect(setting.merchant_lock).to eq(["declined"])
    end

    it "offers it on a declined charge" do
      get hcb_code_path(declined_charge.local_hcb_code)

      expect(response).to have_http_status(:ok)
      expect(menu_links).to include("Allow merchant across #{event.name}")
    end
  end

  shared_examples "can't allow a merchant" do
    it "leaves the organization's allowed merchants alone" do
      permit_merchant

      expect(flash[:success]).to be_nil
      expect(setting.merchant_lock).to eq([])
      expect(card_grant.reload.allowed_merchants).to eq(["other"])
    end

    it "doesn't offer it on a declined charge" do
      get hcb_code_path(declined_charge.local_hcb_code)

      expect(response).to have_http_status(:ok)
      expect(menu_links).to be_empty
    end
  end

  context "as a manager" do
    before { create(:organizer_position, user:, event:, role: :manager) }

    include_examples "can allow a merchant"
  end

  context "as an admin" do
    let(:user) { create(:user, :make_admin) }

    include_examples "can allow a merchant"

    # A grant's ledger has no organization, so only admins get this menu there.
    it "offers it on the ledger item's page" do
      get ledger_item_path(declined_charge.reload.ledger_item)

      expect(response).to have_http_status(:ok)
      expect(menu_links).to include("Allow merchant across #{event.name}")
    end
  end

  context "as a member" do
    before { create(:organizer_position, user:, event:, role: :member) }

    include_examples "can't allow a merchant"
  end

  context "as a reader" do
    before { create(:organizer_position, user:, event:, role: :reader) }

    include_examples "can't allow a merchant"
  end
end
