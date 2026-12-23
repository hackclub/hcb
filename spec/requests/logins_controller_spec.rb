# frozen_string_literal: true

require "rails_helper"

RSpec.describe "LoginsController", type: :request do
  let_it_be(:creator) { create(:user, verified: true) }
  let(:program) { Referral::Program.create!(name: "Referral test program", creator:) }
  let(:link)    { program.links.create!(name: "Primary", creator:) }

  describe "GET /users/auth" do
    it "gives search engines one canonical URL and its own description" do
      get "/users/auth", params: { require_reload: true, return_to: "/my/inbox" }

      page = Nokogiri::HTML(response.body)
      expect(page.css("link[rel=canonical]").map { |link| link["href"] }).to eq([auth_users_url])
      expect(page.css("meta[name=description]").map { |meta| meta["content"] }).to contain_exactly(start_with("Sign in or sign up for HCB"))
    end

    # Signed-out visitors to "/" land here, so this page tells search engines what the site is.
    it "describes the site, HCB, and Hack Club once" do
      get "/users/auth"

      scripts = Nokogiri::HTML(response.body).css("script[type='application/ld+json']")
      expect(scripts.size).to eq(1)
      graph = JSON.parse(scripts.first.text)["@graph"].index_by { |node| node["@type"] }
      expect(graph["WebSite"]).to include("name" => "HCB", "url" => "https://hcb.hackclub.com")
      expect(graph.keys).to contain_exactly("Organization", "Service", "WebSite")
    end
  end

  describe "POST /logins" do
    it "binds a prior referral click to the user signing in" do
      get "/referrals/#{link.slug}"
      attribution = Referral::Attribution.last
      expect(attribution.user).to be_nil

      email = "referred-#{SecureRandom.hex(4)}@example.invalid"
      post "/logins", params: { email:, login: { return_to: "/" } }

      expect(attribution.reload.user).to eq(User.find_by(email:))
    end

    # `#create` rescues everything and redirects to the auth page, so a nil
    # session would surface as a confusing flash rather than a 500.
    it "completes for a visitor who never clicked a referral link and so has no session" do
      email = "direct-#{SecureRandom.hex(4)}@example.invalid"

      expect {
        post "/logins", params: { email:, login: { return_to: "/" } }
      }.to change { Login.count }.by(1)

      expect(response).not_to redirect_to(auth_users_path)
    end
  end
end
