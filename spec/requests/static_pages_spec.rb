# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Static pages", type: :request do
  describe "public information pages" do
    it "gives each page its own description, canonical URL, and share title" do
      { branding_path => "Brand guidelines", roles_path => "User roles", security_path => "Security" }.each do |path, title|
        get "#{path}?utm_source=newsletter"

        page = Nokogiri::HTML(response.body)
        expect(page.css("link[rel=canonical]").map { |link| link["href"] }).to eq(["http://www.example.com#{path}"])
        expect(page.at_css("meta[property='og:url']")["content"]).to eq("http://www.example.com#{path}")
        expect(page.at_css("meta[property='og:title']")["content"]).to eq("#{title} – HCB")
        expect(page.at_css("meta[name=description]")["content"]).not_to start_with("HCB is fiscal sponsorship")
        expect(response.headers["Link"]).to include('<https://hcb.hackclub.com/llms.txt>; rel="index"; type="text/plain"')
      end
    end
  end

  describe "GET /branding" do
    it "emits an absolute Open Graph image URL for social previews" do
      get branding_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('meta property="og:image" content="https://hcb.hackclub.com/brand/hcb-icon-icon-original.png"')
    end
  end

  describe "GET /roles" do
    it "is indexable" do
      get roles_path

      expect(response).to have_http_status(:ok)
      expect(response.headers["X-Robots-Tag"]).to be_nil
    end
  end
end
