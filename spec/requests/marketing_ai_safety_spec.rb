# frozen_string_literal: true

require "rails_helper"

# The /for/ai-safety marketing landing page. Parsed with Nokogiri and compared as text,
# because ERB escapes apostrophes in the raw HTML.
RSpec.describe "AI safety landing page", type: :request do
  def page
    Nokogiri::HTML(response.body)
  end

  def canonical_url
    ai_safety_url(host: Rails.application.routes.default_url_options[:host], protocol: "https")
  end

  describe "GET /for/ai-safety" do
    it "renders for signed-out visitors with the H1, indexable" do
      get ai_safety_path

      expect(response).to have_http_status(:ok)
      expect(page.at_css(".marketing-nav__brand").text.squish).to eq("HCB for AI Safety")
      expect(page.at_css("h1").text.squish).to eq("Fiscal sponsorship for AI safety teams.")
      expect(response.headers["X-Robots-Tag"]).to be_nil
      expect(page.at_css("title").text.scan(" – HCB").size).to eq(1)
    end

    it "shows the dashboard link to signed-in users" do
      user = create(:user, verified: true)
      session = create(:user_session, user:, verified: true, expiration_at: 1.hour.from_now)
      allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)

      get ai_safety_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Dashboard")
    end

    # The canonical URL comes from the configured host, never the query string or Host header.
    it "has a canonical URL without the query string" do
      get ai_safety_path(ref: "x", audience: "funder")

      href = page.at_css("link[rel=canonical]")["href"]
      expect(href).to eq(canonical_url)
      expect(href).not_to include("?")
    end

    # Answer engines read the JSON-LD; it must say exactly what the page says.
    it "emits FAQ JSON-LD matching the visible answers, in order" do
      get ai_safety_path

      graph = JSON.parse(page.at_css("script[type='application/ld+json']").text)["@graph"]
      faq = graph.find { |node| node["@type"] == "FAQPage" }
      expected = helper_faqs

      expect(faq["mainEntity"].map { |q| q["name"] }).to eq(expected.map { |f| f[:q] })
      expect(page.css(".mk-faq__a").map { |a| a.text.squish }).to eq(expected.map { |f| f[:a] })
      expect(graph.find { |node| node["@type"] == "WebPage" }["@id"]).to eq(canonical_url)
    end

    it "puts the team email in the hero, shows the HCB product screenshot, and never mentions PayPal" do
      get ai_safety_path

      expect(page.at_css(".mk-ais__head a[href='mailto:aisafety@hackclub.com']")).to be_present
      expect(page.at_css(".mk-ais-shot img.mk-window__shot")).to be_present
      reply = page.at_css(".mk-ais__head .mk-ais__reply")
      expect(reply.at_css("a[href='mailto:aisafety@hackclub.com']")).to be_present
      expect(reply.css("img").size).to eq(3)
      expect(page.at_css(".mk-ais-ask")).to be_nil
      expect(response.body).not_to include("PayPal")
    end

    # Share cards use the 1200x630 AI safety image, built from the configured host like the canonical URL.
    it "has large share-card meta with an absolute image URL from the configured host" do
      host! "evil.example"
      get ai_safety_path

      image = "https://#{Rails.application.routes.default_url_options[:host]}/brand/ai-safety-og.png"
      expect(page.at_css("meta[property='og:image']")["content"]).to eq(image)
      expect(page.at_css("meta[name='twitter:image']")["content"]).to eq(image)
      expect(page.at_css("meta[property='og:image:width']")["content"]).to eq("1200")
      expect(page.at_css("meta[property='og:image:height']")["content"]).to eq("630")
      expect(page.at_css("meta[name='twitter:card']")["content"]).to eq("summary_large_image")
      expect(page.at_css("meta[property='og:image:alt']")["content"]).to eq("Fiscal sponsorship for AI safety teams on HCB")
    end

    # The phone strip shows 6 logos; lazy-loading them leaves empty slots on first paint.
    it "eager-loads the first 6 funder logos and lazy-loads the rest" do
      get ai_safety_path

      logos = page.css(".mk-funders img")
      expect(logos.first(6).map { |img| img["loading"] }).to all(be_nil)
      expect(logos.drop(6).map { |img| img["loading"] }).to all(eq("lazy"))
    end

    it "presets the audience radio from an allowlisted param only" do
      get ai_safety_path(audience: "funder")
      expect(page.css("input[name='ai_safety_inquiry[audience]'][checked]").map { |i| i["value"] }).to eq(["funder"])

      get ai_safety_path(audience: "admin")
      expect(page.css("input[name='ai_safety_inquiry[audience]'][checked]").map { |i| i["value"] }).to eq(["team"])
    end

    # The due-diligence button fills in the request; other values fill in nothing.
    it "prefills the message for a known request only" do
      get ai_safety_path(audience: "funder", request: "diligence")
      expect(page.at_css("#ai_safety_inquiry_message").text.strip).to start_with("Please send your due-diligence packet")
      expect(page.css("input[name='ai_safety_inquiry[audience]'][checked]").map { |i| i["value"] }).to eq(["funder"])

      get ai_safety_path(request: "<b>hi</b>")
      expect(page.at_css("#ai_safety_inquiry_message").text.strip).to be_empty
    end

    it "keeps a clean ref and drops anything else" do
      get ai_safety_path(ref: "Newsletter_1")
      expect(page.at_css("input[name='ai_safety_inquiry[ref]']")["value"]).to eq("newsletter_1")

      ["<script>", "a" * 65].each do |ref|
        get ai_safety_path(ref:)
        expect(page.at_css("input[name='ai_safety_inquiry[ref]']")["value"]).to be_blank
      end
    end

    it "marks only AI safety as the current page in the nav" do
      get ai_safety_path

      current = page.css("a[aria-current=page]")
      expect(current.map { |a| a.text.squish }).to eq(["AI safety"])
    end

    it "links to the grantmakers section, the due-diligence preset (preserving ref), and the funders page" do
      get ai_safety_path(ref: "newsletter_1")

      hrefs = page.css("a").map { |a| a["href"] }
      expect(hrefs).to include("#grantmakers", "/for/ai-safety?audience=funder&ref=newsletter_1&request=diligence#talk-to-us", "/for/funders")
      expect(page.at_css("#grantmakers")).to be_present
    end

    it "has no em dashes or exclamation marks in the page copy" do
      get ai_safety_path

      main = page.at_css("main")
      main.css("style, script").each(&:remove) # the honeypot's inline style uses !important
      text = main.text
      expect(text).not_to include("\u2014")
      expect(text).not_to include("!")
    end
  end

  # The Markdown version is the page itself, converted, minus navigation and the form.
  describe "GET /for/ai-safety.md" do
    it "returns the page as indexable Markdown" do
      get ai_safety_path(format: :md)

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/markdown")
      expect(response.headers["X-Robots-Tag"]).to be_nil
      expect(response.body).to include("# Fiscal sponsorship for AI safety teams.", "## A 501(c)(3) back office, without building one.", "moved on HCB", "(Within days)", "$465,000", "aisafety@hackclub.com")
      expect(response.body).to include(*helper_faqs.map { |faq| "### #{faq[:q]}" })
      expect(response.body).not_to include("<form", "Ask ChatGPT", "Ford Foundation", "Our team replies", "-$12,400", "<", "\u2014")
      expect(response.body).to include("**7% of incoming grants and donations.** On a $500,000 grant")
    end
  end

  def helper_faqs
    # Same live figures the page interpolates (the test cache is a null store, so they're recomputed).
    MarketingController.helpers.ai_safety_faqs(stats: MarketingController.new.send(:funder_stats))
  end
end
