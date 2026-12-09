# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Error pages", type: :request do
  let(:reload_meta) { '<meta name="turbo-visit-control" content="reload">' }

  describe "GET /504" do
    it "asks Turbo to reload the browser on a full page" do
      get "/504"

      expect(response).to have_http_status(:gateway_timeout)
      expect(response.body).to include(reload_meta)
      expect(response.body).not_to include('<turbo-frame id="merchants_filter">')
    end

    it "renders into the requesting turbo frame instead of reloading" do
      get "/504", headers: { "Turbo-Frame" => "merchants_filter" }

      expect(response).to have_http_status(:gateway_timeout)
      expect(response.body).to include('<turbo-frame id="merchants_filter">')
      expect(response.body).to include("This request timed out.")
      expect(response.body).not_to include(reload_meta)
    end
  end

  describe "GET /500" do
    it "renders into the requesting turbo frame instead of reloading" do
      get "/500", headers: { "Turbo-Frame" => "merchants_filter" }

      expect(response).to have_http_status(:internal_server_error)
      expect(response.body).to include('<turbo-frame id="merchants_filter">')
      expect(response.body).not_to include(reload_meta)
    end
  end

  describe "a request that times out" do
    let(:organizer) { create(:user) }
    let(:event) { create(:event, organizers: [organizer]) }

    before do
      allow_any_instance_of(SessionsHelper)
        .to receive(:find_current_session)
        .and_return(create(:user_session, user: organizer, expiration_at: 1.hour.from_now))
      allow_any_instance_of(EventsController)
        .to receive(:merchants_filter)
        .and_raise(Rack::Timeout::RequestTimeoutException.new({}))
    end

    it "renders the timeout into the requesting turbo frame" do
      get "/#{event.slug}/merchants_filter", params: { ledger: true }, headers: { "Turbo-Frame" => "merchants_filter" }

      expect(response.body).to include('<turbo-frame id="merchants_filter">')
      expect(response.body).to include("This request timed out.")
      expect(response.body).not_to include(reload_meta)
    end
  end
end
