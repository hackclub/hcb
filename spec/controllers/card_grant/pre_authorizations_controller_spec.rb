# frozen_string_literal: true

require "rails_helper"

RSpec.describe CardGrant::PreAuthorizationsController do
  include SessionSupport
  render_views

  let(:event) { create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate) }
  let(:card_grant) do
    card_grant = create(:card_grant, event:)
    card_grant.update_columns(user_id: card_grant.stripe_card.user.id)
    card_grant.reload
  end
  let!(:pre_authorization) do
    CardGrant::PreAuthorization.create!(card_grant:).tap do |pre_authorization|
      pre_authorization.screenshots.attach(io: File.open(Rails.root.join("spec/fixtures/files/receipt.png")), filename: "cart.png", content_type: "image/png")
    end
  end

  def organizer(role) = create(:organizer_position, event:, role:).user

  describe "#show" do
    it "doesn't link a non-http product URL" do
      # The format validation only checks that an http(s) URL appears somewhere
      # in the string, so this saves.
      pre_authorization.update_columns(product_url: "javascript:alert(1)//http://example.com", aasm_state: "submitted")
      create_session(card_grant.user, verified: true)

      get(:show, params: { card_grant_id: card_grant.hashid })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("javascript:alert(1)//http://example.com")
      expect(response.body).not_to include('href="javascript:')
    end

    it "gives the grantee the form for a draft" do
      create_session(card_grant.user, verified: true)

      get(:show, params: { card_grant_id: card_grant.hashid })

      expect(response.body).to include('name="card_grant_pre_authorization[product_url]"', "Upload screenshot", "Remove all", 'form="pre_authorization_form"')
    end

    it "shows a manager the grantee's draft without the form" do
      create_session(organizer(:manager), verified: true)

      get(:show, params: { card_grant_id: card_grant.hashid })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("1 screenshot uploaded")
      ['name="card_grant_pre_authorization[product_url]"', "Upload screenshot", "Remove all", 'form="pre_authorization_form"'].each do |control|
        expect(response.body).not_to include(control)
      end
    end
  end

  describe "#update" do
    let(:params) { { card_grant_id: card_grant.hashid, card_grant_pre_authorization: { product_url: "https://example.com/item" } } }

    it "lets the grantee submit their draft" do
      create_session(card_grant.user, verified: true)

      patch(:update, params:)

      expect(pre_authorization.reload).to be_submitted
      expect(pre_authorization.product_url).to eq("https://example.com/item")
    end

    it "doesn't let a reader submit the grantee's draft" do
      create_session(organizer(:reader), verified: true)

      patch(:update, params:)

      expect(pre_authorization.reload).to be_draft
      expect(pre_authorization.product_url).to be_nil
    end
  end

  describe "#clear_screenshots" do
    def clear_screenshots_as(user)
      create_session(user, verified: true)
      post(:clear_screenshots, params: { card_grant_id: card_grant.hashid })
      pre_authorization.reload
    end

    it "lets the grantee clear a draft's screenshots" do
      clear_screenshots_as(card_grant.user)

      expect(pre_authorization.screenshots).not_to be_attached
    end

    it "keeps the screenshots once the pre-authorization is submitted" do
      pre_authorization.update_columns(product_url: "https://example.com/item", aasm_state: "submitted")

      clear_screenshots_as(card_grant.user)

      expect(response).to redirect_to(card_grant_pre_authorizations_path(card_grant))
      expect(flash[:error]).to eq("You can only update an unsubmitted pre-authorization.")
      expect(pre_authorization.screenshots).to be_attached
    end

    it "doesn't let a reader clear a draft's screenshots" do
      clear_screenshots_as(organizer(:reader))

      expect(pre_authorization.screenshots).to be_attached
    end

    it "doesn't let an auditor clear a draft's screenshots" do
      clear_screenshots_as(create(:user, :make_auditor))

      expect(pre_authorization.screenshots).to be_attached
    end
  end
end
