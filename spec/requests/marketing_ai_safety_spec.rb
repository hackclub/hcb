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
      assert_select ".hcb-sub-brand[href=?] .hcb-sub-word", root_path, text: "HCB"
      expect(page.at_css("h1").text.squish).to eq("Accept research grants without forming a nonprofit.")
      expect(page.at_css(".mk-ais__qualifier").text.squish).to eq("For committed grants or grants in final diligence.")
      expect(response.headers["X-Robots-Tag"]).to be_nil
      expect(page.at_css("title").text.scan(" – HCB").size).to eq(1)
    end

    it "gives each audience a guide with matching section links" do
      {
        ai_safety_path             => [%w[how-it-works pay-for foundation questions talk-to-us], 16],
        ai_safety_grantmakers_path => [%w[oversight programs grant-budget foundation questions talk-to-us], 12]
      }.each do |path, (sections, faq_count)|
        get path

        expect(response).to have_http_status(:ok)
        expect(response.headers["X-Robots-Tag"]).to be_nil

        expect(page.css(".ais-content > section").map { |section| section["id"] }).to eq(sections)
        expect(page.css(".ais-index a").map { |link| link["href"] }).to eq(sections.map { |id| "##{id}" })
        expect(page.css("#grant-amount").size).to eq(1)
        expect(page.css(".ais-faq .mk-faq__a").size).to eq(faq_count)
      end
    end

    it "shows the live platform figures with the foundation's credentials" do
      allow_any_instance_of(MarketingController).to receive(:funder_stats).and_return(moved: "$150M+", organizations: "8,200+", founded: "2018")

      get ai_safety_path

      expect(page.at_css("#foundation .ais-stats").text.squish).to eq("$150M+ moved on HCB across 8,200+ organizations.")
    end

    it "keeps the fee explanation brief on both guides" do
      [ai_safety_path, ai_safety_grantmakers_path].each do |path|
        get path

        expect(page.at_css("#fees details").text).to include("For most projects, no.", "$500 minimum")
        expect(page.at_css("main").text).not_to include("$25 fee")
      end
    end

    it "shows the worked example until the fee calculator connects" do
      get ai_safety_path

      expect(page.at_css("#grant-amount")["value"]).to eq("500,000")
      expect(page.at_css(".mk-ais-calculator[hidden]")).to be_present
      expect(page.at_css("#fees [data-grant-fee-target=example]").text).to include("$465,000")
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
      get ai_safety_path(ref: "x", audience: "team")

      href = page.at_css("link[rel=canonical]")["href"]
      expect(href).to eq(canonical_url)
      expect(href).not_to include("?")
    end

    # Answer engines read the JSON-LD; it must say exactly what the page says.
    it "emits audience-specific FAQ JSON-LD matching the visible Q&A pairs, in order" do
      { ai_safety_path => "team", ai_safety_grantmakers_path => "funder" }.each do |path, audience|
        get path

        graph = JSON.parse(page.at_css("script[type='application/ld+json']").text)["@graph"]
        faq = graph.find { |node| node["@type"] == "FAQPage" }
        expected = helper_faqs(audience:)
        rendered_questions = page.css(".ais-faq > summary").map { |q| q.text.squish }
        rendered_answers = page.css(".mk-faq__a").map { |a| a.text.squish }

        expect(rendered_questions).to eq(expected.map { |f| f[:q] })
        expect(rendered_answers).to eq(expected.map { |f| f[:a] })
        expect(faq["mainEntity"].map { |q| q["name"] }).to eq(rendered_questions)
        expect(faq["mainEntity"].map { |q| q.dig("acceptedAnswer", "text") }).to eq(rendered_answers)
        expected_url = audience == "funder" ? "#{canonical_url}/grantmakers" : canonical_url
        expect(graph.find { |node| node["@type"] == "WebPage" }["@id"]).to eq(expected_url)
      end
    end

    # The question row is a flex container, so text beside the no-wrap "501(c)(3)" would be spaced apart from it.
    it "keeps each FAQ question together in one element" do
      [ai_safety_path, ai_safety_grantmakers_path].each do |path|
        get path

        questions = page.css("#questions summary")
        expect(questions.map(&:text)).to include(a_string_including("501(c)(3)"))
        expect(questions.map { |question| question.children.size }).to all(eq(1))
      end
    end

    it "puts named contacts in the hero, shows a consistent example ledger, and never mentions PayPal" do
      get ai_safety_path

      expect(page.at_css(".mk-ais__head a[href='mailto:aisafety@hackclub.com']")).to be_present
      ledger = page.at_css(".ais-ledger")
      expect(ledger.css("th").map { |th| th.text.squish }).to eq(%w[Type Date Memo Amount Author])
      expect(ledger["data-ais-ledger-export-value"]).not_to include("running_balance_usd")
      expect(page.at_css(".ais-ledger th.ais-ledger__date")).to be_present
      expect(page.at_css(".ais-ledger .statset")).to be_present
      expect(page.css(".ais-ledger tr.transaction").size).to eq(12)
      expect(page.css(".ais-ledger tr.transaction--positive").size).to eq(1)
      expect(page.css(".ais-ledger tr.transaction--negative").size).to eq(11)
      expect(page.css(".ais-ledger template[data-ais-ledger-template]").size).to eq(12)
      expect(page.at_css("dialog#ais_ledger_popover.modal--popover")).to be_present
      expect(page.at_css(".ais-ledger").text).to include("Meridian Eval Lab", "$384,210.00", "$500,000.00", "$115,790.00", "LAMBDA LABS", "UK EOR Payroll")
      reply = page.at_css(".mk-ais__head .mk-ais__reply")
      expect(reply.at_css("a[href='mailto:aisafety@hackclub.com']")).to be_present
      expect(reply.text).to include("Melanie, Paul, or Gary will reply within one business day.")
      expect(reply.css("img").size).to eq(3)
      expect(page.at_css(".mk-ais-ask")).to be_nil
      expect(response.body).not_to include("PayPal")
    end

    it "marks the example ledger read-only on the grantmaker guide" do
      get ai_safety_grantmakers_path

      expect(page.at_css(".ais-ledger .ais-ledger__mode-badge").text.squish).to eq("Read-only access")
      expect(page.at_css("dialog#ais_ledger_popover.modal--popover")).to be_present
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

    it "features six funders after the research hero or grant oversight, and shows every logo once" do
      {
        ai_safety_path             => ".ais-hero + .ais-funder-strip",
        ai_safety_grantmakers_path => "#oversight"
      }.each do |path, placement|
        get path

        featured = page.css("#{placement} .ais-funders img").map { |img| img["alt"] }
        expect(featured.size).to eq(6)
        expect(featured.first(2)).to eq(["Future of Life Institute", "Founders Pledge"])
        expect(page.at_css("#{placement} figcaption").text).to eq("Teams on HCB have received grants from")
        other = page.css("#foundation .ais-funders img").map { |img| img["alt"] }
        expect(featured + other).to match_array(MarketingController.helpers.funder_logos.pluck(:name))
      end
    end

    it "presets the audience radio from an allowlisted param only" do
      get ai_safety_grantmakers_path
      expect(page.css("input[name='ai_safety_inquiry[audience]'][checked]").map { |i| i["value"] }).to eq(["funder"])

      get ai_safety_path(audience: "admin")
      expect(page.css("input[name='ai_safety_inquiry[audience]'][checked]").map { |i| i["value"] }).to eq(["team"])
    end

    # The due-diligence button fills in the request; other values fill in nothing.
    it "prefills the message for a known request only" do
      get ai_safety_grantmakers_path(request: "diligence")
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

    it "shows the shared guide navigation and HCB footer on both pages" do
      [ai_safety_path, ai_safety_grantmakers_path].each do |path|
        get path
        assert_select ".hcb-sub-links a[href=?]", ai_safety_path, text: "For AI safety"
        assert_select ".hcb-sub-links a[aria-current=page][href=?]", ai_safety_path if path == ai_safety_path
        assert_select ".hcb-subnav a[href=?]", root_path(anchor: "fees")
        assert_select ".hcb-subnav a[href=?]", new_application_path, text: "Apply"
        assert_select ".hcb-sub-signin[href=?]:not([data-modal])", auth_users_path, text: "Sign in"
        assert_select ".hcb-subnav a[href=?]", funders_path
        assert_select "body > footer", text: /Stripe and issued by Celtic Bank/
        assert_select "body > footer", text: /Column N\.A\., Member FDIC/
        assert_select "body > footer", text: /81-2908499/
      end
    end

    it "keeps the referral through the grantmaker guide, clickable packet links, and diligence modal" do
      get ai_safety_path(ref: "newsletter_1")
      path = page.at_css(".ais-hero .ais-button + #grantmakers a")["href"]
      expect(path).to eq("/for/ai-safety/grantmakers?ref=newsletter_1")
      expect(page.css(".ais-content .ais-crosslink")).to be_empty

      get path
      packet_href = "/for/ai-safety/grantmakers?ref=newsletter_1&request=diligence#talk-to-us"
      expect(page.at_css(".hcb-subnav a[href^='/for/ai-safety?']")["href"]).to eq("/for/ai-safety?ref=newsletter_1")
      expect(page.at_css(".ais-hero .ais-button + .ais-crosslink a")["href"]).to eq("/for/ai-safety?ref=newsletter_1")
      expect(page.css(".ais-content .ais-crosslink")).to be_empty
      expect(page.at_css(".ais-packet").text).to include("Form W-9", "Audited financial statements")
      packet_links = page.css(".ais-packet li a").to_a
      expect(packet_links.size).to eq(5)
      form_990_link = packet_links.find { |a| a.text.squish == "Recent Form 990s" }
      expect(form_990_link["href"]).to eq("https://projects.propublica.org/nonprofits/organizations/812908499")
      expect(form_990_link["data-modal"]).to be_nil
      modal_links = packet_links - [form_990_link]
      expect(modal_links.size).to eq(4)
      expect(modal_links.map { |a| a["href"] }).to all(eq(packet_href))
      expect(modal_links.map { |a| a["data-modal"] }).to all(eq("diligence-modal"))
      expect(modal_links.map { |a| a["aria-label"] }).to all(start_with("Request due-diligence packet"))
      expect(page.at_css(".ais-hero .ais-button")["href"]).to eq(packet_href)
      expect(page.at_css(".ais-hero .ais-button")["data-modal"]).to eq("diligence-modal")
      modal = page.at_css("dialog#diligence-modal")
      expect(modal).to be_present
      expect(page.css("#subtitle").size).to eq(1)
      expect(page.css("#diligence_modal_subtitle").size).to eq(1)
      expect(page.at_css("meta[name=description]")["content"]).not_to include("instant")
      expect(modal.at_css("form")["action"]).to eq(ai_safety_inquiry_path)
      expect(modal.at_css("input[name='ai_safety_inquiry[request]']")["value"]).to eq("diligence")
      expect(modal.at_css("input[name='ai_safety_inquiry[audience]']")["value"]).to eq("funder")
      expect(modal.at_css("input[name='ai_safety_inquiry[ref]']")["value"]).to eq("newsletter_1")
      expect(modal.at_css("textarea[name='ai_safety_inquiry[message]']").text).to be_blank
      expect(page.css("main a[href='/for/funders']")).to be_empty
    end

    it "redirects old grantmaker links and keeps the request and campaign" do
      get ai_safety_path(audience: "funder", request: "diligence", ref: "spring", utm_source: "mail")

      expect(response).to have_http_status(:moved_permanently)
      expect(response).to redirect_to(ai_safety_grantmakers_path(request: "diligence", ref: "spring", utm_source: "mail"))
      follow_redirect!
      expect(page.at_css("textarea").text).to include("due-diligence packet")
    end

    it "gives the grantmaker page its own search and share metadata" do
      get ai_safety_grantmakers_path(ref: "spring")

      url = "#{canonical_url}/grantmakers"
      expect(page.at_css("link[rel=canonical]")["href"]).to eq(url)
      expect(page.at_css("meta[property='og:url']")["content"]).to eq(url)
      expect(page.at_css("meta[property='og:image']")["content"]).to end_with("/ai-safety-grantmakers-og.png")
      expect(page.at_css("link[type='text/markdown']")["href"]).to eq("#{url}.md")
      expect(page.at_css("title").text).to include("Funding AI safety research")
    end

    it "has no em dashes, exclamation marks, or Model A violations on either guide" do
      [ai_safety_path, ai_safety_grantmakers_path].each do |path|
        get path

        main = page.at_css("main")
        main.css("style, script").each(&:remove) # the honeypot's inline style uses !important
        text = main.text
        expect(text).not_to include("\u2014"), path
        expect(text).not_to include("!"), path
        expect(text).to include("Model A"), path
        # Researchers can be independent, but sponsored projects are foundation programs.
        expect(page.at_css(".mk-ais__head").text.squish).not_to match(/independent(?! researchers)/i), path
      end
    end

    it "respects the shared dark theme preference" do
      cookies[:theme] = "dark"
      get ai_safety_path

      assert_select "html[data-dark=true]"
      assert_select "meta[name=theme-color][content='#17171d']"
    end
  end

  # The Markdown version is the page itself, converted, minus navigation and the form.
  describe "GET /for/ai-safety.md" do
    it "exports the grantmaker guide with its own source link and every grantmaker FAQ answer" do
      get ai_safety_grantmakers_path(format: :md)

      expect(response.media_type).to eq("text/markdown")
      expect(response.body).to include("Source: #{canonical_url}/grantmakers", "# Fund AI safety research", "## Grant oversight", "## Due-diligence packet")
      helper_faqs(audience: "funder").each do |faq|
        expect(response.body).to include("#### #{faq[:q]}", faq[:a])
      end
      expect(response.body).not_to include("## Getting sponsored", "Send packet request", "Receiving a grant?")
    end

    it "returns the page as indexable Markdown with clean heading order and every FAQ answer" do
      get ai_safety_path(format: :md)

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/markdown")
      expect(response.headers["X-Robots-Tag"]).to be_nil
      expect(response.body).to include(
        "# Accept research grants without forming a nonprofit.",
        "## Fees",
        "### Are there any other fees?",
        "## Getting sponsored",
        "## You choose the research questions, methods, and publications.",
        "## Grant oversight",
        "## Funding a program",
        "## Due-diligence packet",
        "#{canonical_url}/grantmakers.md",
        "Within days",
        "$465,000",
        "aisafety@hackclub.com"
      )
      expect(response.body.index("## Fees")).to be < response.body.index("### Are there any other fees?")
      helper_faqs.each do |faq|
        expect(response.body).to include("#### #{faq[:q]}", faq[:a])
      end
      expect(response.body).not_to include("Grant amount (USD)", "<form", "Ask ChatGPT", "Ford Foundation", "Our team replies", "-$12,400", "<", "\u2014", "Making a grant?", "Receiving a grant?")
      expect(response.body).to include("**7% of incoming grants and donations,**")
    end
  end

  def helper_faqs(audience: "team")
    # Same live figures the page interpolates (the test cache is a null store, so they're recomputed).
    MarketingController.helpers.ai_safety_faqs(stats: MarketingController.new.send(:funder_stats), audience:)
  end
end
