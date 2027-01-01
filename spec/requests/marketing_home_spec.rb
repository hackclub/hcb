# frozen_string_literal: true

require "rails_helper"

# The general HCB landing page (marketing#home). Previewable at /for/organizations, and shown
# at / to signed-out visitors (instead of the sign-in page) when the hcb_landing_page flag is on.
RSpec.describe "HCB landing page", type: :request do
  describe "GET /for/organizations" do
    it "renders for signed-out visitors with apply and log in calls to action" do
      get organizations_landing_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("The foundation for your nonprofit.")
      expect(response.body).to include(apply_path)
      expect(response.body).to include("Log in")
    end

    it "is indexable" do
      get organizations_landing_path

      expect(response.headers["X-Robots-Tag"]).to be_blank
    end
  end

  describe "GET / while signed out" do
    it "redirects to sign in when the landing page flag is off" do
      Flipper.disable(MarketingController::HOME_FLAG)

      get root_path

      expect(response).to redirect_to(auth_users_path(require_reload: true))
    end

    context "with the landing page flag on" do
      before { Flipper.enable(MarketingController::HOME_FLAG) }

      it "renders the landing page instead of redirecting to sign in" do
        get root_path

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("The foundation for your nonprofit.")
        expect(response.headers["X-Robots-Tag"]).to be_blank
      end

      it "still sends ?signup links straight to the sign-up flow" do
        get root_path(signup: true)

        expect(response).to redirect_to(auth_users_path(require_reload: true, signup: true))
      end
    end
  end
end
