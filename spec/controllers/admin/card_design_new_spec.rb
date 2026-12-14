# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminController, type: :controller do
  include SessionSupport

  before { create_session(create(:user, :make_admin), verified: true) }

  describe "#stripe_card_personalization_design_new" do
    render_views

    it "renders the form" do
      get :stripe_card_personalization_design_new

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(%(name="name"))
      expect(response.body).to include(%(name="color"))
      expect(response.body).to include(%(name="logo"))
    end

    it "refills the name and color sent back after a failed create, escaping the name" do
      get :stripe_card_personalization_design_new, params: { name: %("><script>alert(1)</script>), color: "white" }

      expect(response.body).to include(%(value="&quot;&gt;&lt;script&gt;alert(1)&lt;/script&gt;"))
      expect(response.body).not_to include("<script>alert(1)</script>")
      expect(response.body).to include(%(<option selected="selected" value="white">))
    end
  end

  describe "#stripe_card_personalization_design_create" do
    # The file field is `required`, but the action used to `return` on a missing
    # logo, answering a bare 204 rather than telling the admin anything.
    it "sends the admin back with an error when the logo is missing" do
      post :stripe_card_personalization_design_create, params: { name: "Sapphire", color: "white" }

      expect(response).to redirect_to(stripe_card_personalization_design_new_admin_index_path(name: "Sapphire", color: "white"))
      expect(flash[:error]).to eq("A PNG logo is required.")
    end

    it "still creates the design and returns to the list when a logo is given" do
      allow(StripeCardService::PersonalizationDesign::Create).to receive(:new).and_return(double(run: true))

      post :stripe_card_personalization_design_create, params: {
        name: "Orpheus",
        color: "black",
        logo: fixture_file_upload(Rails.root.join("spec/fixtures/files/receipt.png"), "image/png"),
      }

      expect(response).to redirect_to(stripe_card_personalization_designs_admin_index_path)
      expect(flash[:success]).to eq("Successfully created Orpheus")
    end

    it "surfaces a failure from Stripe instead of 500ing, and still reports it" do
      error = StandardError.new("Stripe said no")
      allow(StripeCardService::PersonalizationDesign::Create).to receive(:new).and_raise(error)
      expect(Rails.error).to receive(:report).with(error)

      post :stripe_card_personalization_design_create, params: {
        name: "Sapphire",
        color: "white",
        logo: fixture_file_upload(Rails.root.join("spec/fixtures/files/receipt.png"), "image/png"),
      }

      expect(response).to redirect_to(stripe_card_personalization_design_new_admin_index_path(name: "Sapphire", color: "white"))
      expect(flash[:error]).to eq("Stripe said no")
    end
  end
end
