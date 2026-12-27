# frozen_string_literal: true

require "rails_helper"

RSpec.describe Users::WrappedController do
  include SessionSupport

  let_it_be(:user) { create(:user) }

  before { create_session(user, verified: true) }

  after do
    Flipper.disable(:bank_wrapped)
    Flipper.disable(:bank_wrapped_discoverability)
  end

  context "without bank_wrapped" do
    # Only bank_wrapped grants access; discoverability just controls the nudges.
    before { Flipper.enable(:bank_wrapped_discoverability) }

    it "turns the user away from the page without computing any metrics" do
      expect(Metric::User::TotalSpent).not_to receive(:from)

      get :index

      expect(response.body).to include("HCB Wrapped coming soon!")
    end

    it "turns the user away from the data download without computing any metrics" do
      expect(Metric::User::TotalSpent).not_to receive(:from)

      get :data

      expect(response.body).to include("HCB Wrapped coming soon!")
      expect(response.headers["Content-Disposition"]).to be_nil
    end
  end

  context "with bank_wrapped" do
    before do
      Flipper.enable(:bank_wrapped, user)
      allow(controller).to receive(:set_data) { controller.instance_variable_set(:@data, { individual: {} }) }
    end

    it "serves the data download" do
      get :data

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq("individual" => {})
    end
  end
end
