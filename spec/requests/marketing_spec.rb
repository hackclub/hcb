# frozen_string_literal: true

require "rails_helper"

# The /for/funders marketing landing page.
#
# Intent/context that isn't obvious from the code or copy:
# - It lives outside the authenticated app shell: it skips the global sign-in requirement
#   and policy checks, and renders with the lightweight "marketing" layout.
# - Unlike the rest of the app (which sends a noindex X-Robots-Tag), this page is
#   *deliberately* indexable — it's public marketing meant to be found in search.
# - "HCB by Hack Club": Hack Club (legally The Hack Foundation) is the 501(c)(3); HCB is the
#   platform it operates. The page never claims HCB itself is the charity.
RSpec.describe "Funders landing page", type: :request do
  describe "GET /for/funders" do
    it "renders for signed-out visitors" do
      get funders_path

      expect(response).to have_http_status(:ok)
      page = Nokogiri::HTML(response.body)
      expect(page.at_css("h1").text).to eq("Fund one project or an entire program.")
      expect(page.at_css(".ais-hero .ais-button")["href"]).to eq("#talk-to-us")
      expect(page.at_css(".ais-hero .ais-button + .ais-crosslink a")["href"]).to eq("https://hackclub.com/fiscal-sponsorship")
      expect(page.at_css("#reporting .ais-ledger__mode-badge").text).to eq("Read-only access")
    end

    it "links to each visible guide section with and without the FAQ" do
      [false, true].each do |show_faq|
        Flipper.enable(MarketingController::COMPARISON_FAQ_FLAG) if show_faq
        get funders_path

        page = Nokogiri::HTML(response.body)
        sections = page.css(".ais-content > section").map { |section| "##{section['id']}" }
        expect(page.css(".ais-index a").map { |link| link["href"] }).to eq(sections)
        expect(sections.include?("#questions")).to eq(show_faq)
      end
    end

    it "shows an accurate, read-only example grant plan before JavaScript loads" do
      get funders_path

      page = Nokogiri::HTML(response.body)
      amounts = page.css(".grant-planner input[readonly]").map { |field| field["value"].delete("$,").to_i }
      expect(amounts.sum).to eq(100_000)
      expect(page.at_css(".grant-planner output").text).to eq("$100,000")
    end

    # The final CTA's inquiry form has name, email and a *required* message. Funders who
    # skipped the (formerly optional) note left the team with nothing to research before
    # replying, so the field is required and prompts them on what to write.
    it "renders the inquiry form with a required, prompted message field" do
      get funders_path

      expect(response.body).to include('name="name"')
      textarea = Nokogiri::HTML(response.body).at_css('textarea[name="message"]')
      expect(textarea).to be_present
      expect(textarea["required"]).not_to be_nil
      expect(response.body).to include("What are you looking to fund?")
      expect(response.body).to include("budget, and your timeline")
    end

    it "keeps campaign discovery in the footer" do
      get funders_path

      page = Nokogiri::HTML(response.body)
      expect(page.css(".marketing-nav a").map { |link| link["href"] }).to eq([root_path, auth_users_path, "#talk-to-us"])
      expect(page.css("main a[href*='/for/ai-safety']")).to be_empty
      expect(page.css(".marketing-footer a").map { |link| link["href"] }).to include(ai_safety_path, ai_safety_grantmakers_path)
      current = page.css(".marketing-footer a[aria-current=page]")
      expect(current.map { |a| a.text.squish }).to eq(["For funders"])
    end

    # A long message plus a bad email used to overflow the 4 KB session cookie and 500.
    it "redirects, not 500s, on a long message with a bad email" do
      post funder_inquiry_path, params: { email: "bad", message: "x" * 3_000 }

      expect(response).to have_http_status(:found)
    end

    # Signed-out funders are funnelled to "Talk to our team" (which scrolls to the inquiry
    # form), NOT to signup — we want a conversation first, not a self-serve account.
    it "shows the signed-out nav (Log in / Talk to our team), not a dashboard link" do
      get funders_path

      expect(response.body).to include("Log in")
      expect(response.body).to include("Talk to our team")
      expect(response.body).not_to include(">Dashboard<")
    end

    # The rest of the app is noindex; this page opts back in (an after_action strips the
    # X-Robots-Tag) so search engines can surface it.
    it "is indexable (does not set a noindex X-Robots-Tag)" do
      get funders_path

      expect(response.headers["X-Robots-Tag"]).to be_blank
    end

    # Hack Club is the 501(c)(3) and HCB is the service it runs. The `@id`s match
    # hackclub.com/fiscal-sponsorship, so both sites describe the same two things.
    it "describes the page, HCB, and Hack Club as linked structured data" do
      Flipper.enable(MarketingController::COMPARISON_FAQ_FLAG)
      get funders_path

      page = Nokogiri::HTML(response.body)
      scripts = page.css("script[type='application/ld+json']")
      expect(scripts.size).to eq(1)
      graph = JSON.parse(scripts.first.text)["@graph"].index_by { |node| node["@type"] }

      expect(graph["Organization"]).to include("@id" => "https://hackclub.com/#organization", "name" => "Hack Club", "legalName" => "The Hack Foundation")
      expect(graph["Service"]).to include("@id" => "https://hackclub.com/fiscal-sponsorship#hcb", "name" => "HCB", "provider" => { "@id" => "https://hackclub.com/#organization" })
      expect(graph["Service"]["audience"].map { |audience| audience["audienceType"] }).to include("Adult-led charitable projects and nonprofits")
      expect(graph["WebPage"]).to include("@id" => funders_url, "about" => { "@id" => "https://hackclub.com/fiscal-sponsorship#hcb" })
      expect(graph["FAQPage"]["mainEntity"].map { |question| question["name"] }).to eq(page.css("#questions .ais-faq > summary").map { |summary| summary.text.squish })
    end

    it "tells agents where the Markdown version, llms.txt, and the help center are" do
      get funders_path

      expect(response.headers["Link"]).to include(
        %(<#{funders_url}.md>; rel="alternate"; type="text/markdown"),
        '<https://hcb.hackclub.com/llms.txt>; rel="index"; type="text/plain"',
        '<https://help.hcb.hackclub.com/>; rel="help"',
        "rel=preload" # Rails' own preload links are kept
      )
      expect(Nokogiri::HTML(response.body).at_css("link[rel=alternate][type='text/markdown']")["href"]).to eq("#{funders_url}.md")
    end
  end

  # The Markdown version is the page itself, converted, minus navigation, the planner, and the form.
  describe "GET /for/funders.md" do
    it "returns the page as Markdown that points search engines back to the HTML page" do
      get funders_path(format: :md)

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/markdown")
      expect(response.headers["X-Robots-Tag"]).to be_nil
      expect(response.headers["Link"]).to include(%(<#{funders_url}>; rel="canonical"))
      expect(response.body).to include(
        "Source: #{funders_url}",
        "# Fund one project or an entire program.",
        "## Making a grant",
        "#### Reboot: Publication & community on tech and society",
        "| Capability | HCB | Private foundation | Donor-advised fund |",
        "## The foundation"
      )
      expect(response.body).not_to include("Grant planner", "Discuss your grants")
    end

    # Already-authenticated visitors get a direct path back to their dashboard instead of the
    # signed-out login link.
    it "shows a dashboard link for signed-in users instead of login" do
      user = create(:user, verified: true)
      session = create(:user_session, user:, verified: true, expiration_at: 1.hour.from_now)
      allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)

      get funders_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Dashboard")
      expect(response.body).not_to include(">Log in<")
    end
  end

  # The "Funders on HCB" testimonials block is gated behind its own flag. The Mitchell
  # Hashimoto quote is adapted from public material and still pending sign-off — so the page
  # stays public while this section is hidden until the quote is approved, then it's flipped
  # on without a deploy. (The Argosy story now ships ungated in its own section.)
  describe "Funders on HCB testimonials section" do
    it "is hidden by default so the page can launch before the quotes are approved" do
      get funders_path

      expect(response.body).not_to include("Funders on HCB")
    end

    it "appears once the testimonials flag is enabled" do
      Flipper.enable(MarketingController::TESTIMONIALS_FLAG)

      get funders_path

      expect(response.body).to include("Funders on HCB")
      expect(response.body).to include("Mitchell Hashimoto")
    end
  end

  describe "project stories" do
    it "shows Ghostty and only shows Public Grids after approval" do
      get funders_path

      expect(response.body).to include("ghostty.org")
      expect(response.body).to include("Ghostty")
      expect(response.body).not_to include("Public Grids")

      Flipper.enable(MarketingController::PUBLIC_GRIDS_FLAG)
      get funders_path

      expect(response.body).to include("Public Grids")
    end
  end

  describe "Argosy case study" do
    it "shows the Argosy Foundation case study" do
      get funders_path

      expect(response.body).to include("Case study")
      expect(response.body).to include("Argosy Foundation")
    end
  end

  # The HCB vs. private-foundation vs. DAF comparison table. Its detail rows ship EXPANDED
  # in the server HTML and are collapsed by the funders-compare Stimulus controller, so the
  # evidence-rich copy and IRS sources are present for AI crawlers and no-JS visitors (this
  # page is deliberately indexable). AI crawlers don't run JS, so any content that only
  # appeared after client-side rendering would be invisible to them.
  describe "comparison table" do
    before { Flipper.enable(MarketingController::COMPARISON_FAQ_FLAG) }

    it "renders the funder-facing comparison rows" do
      get funders_path

      expect(response.body).to include("Practical minimum to be worth it")
      expect(response.body).to include("Back office")
      expect(response.body).to include("Mandatory annual payout")
      expect(response.body).to include("Layered fees")
    end

    # The AI-SEO premise: the detail copy and cited sources must be in the raw HTML, and
    # expanded by default — the controller collapses them only once JS is running.
    it "server-renders the expandable detail copy and IRS sources, expanded by default" do
      get funders_path

      expect(response.body).to include("expenditure responsibility")
      expect(response.body).to include("1.39% excise tax on net investment income")
      expect(response.body).to include("irs.gov")
      expect(response.body).to include('aria-expanded="true"')
    end

    # Answer-first interceptor line that doubles as a citable passage for AI engines.
    it "shows the answer-first interceptor caption" do
      get funders_path

      expect(response.body).to include("Fund a charitable project tax-deductibly from day one")
    end
  end

  describe "POST /for/funders/inquiry" do
    let(:valid_params) { { email: "ada@example.org", name: "Ada Lovelace", message: "Interested in regranting." } }

    it "records the referral and sends separate emails to the funder and the outreach team" do
      team = %w[melanie@example.org paul@example.org gary@example.org]
      allow(User).to receive(:find_by_public_id).and_call_original
      FunderInquiryMailer::TEAM_USER_IDS.zip(team).each do |id, email|
        allow(User).to receive(:find_by_public_id).with(id).and_return(build_stubbed(:user, email:))
      end

      expect do
        perform_enqueued_jobs do
          post funder_inquiry_path, params: valid_params.merge(ref: "Newsletter_1", audience: "team", page: "ai_safety")
        end
      end.to change(MarketingInquiry, :count).by(1).and change(ActionMailer::Base.deliveries, :size).by(2)

      expect(MarketingInquiry.last).to have_attributes(**valid_params, page: "funders", audience: "funder", ref: "newsletter_1")
      confirmation, notification = ActionMailer::Base.deliveries.last(2)
      expect(confirmation.to).to eq(["ada@example.org"])
      expect(confirmation.reply_to).to match_array(team)
      expect(confirmation.cc).to be_blank
      expect(confirmation.bcc).to be_blank
      expect(notification.to).to match_array(team)
      expect(notification.reply_to).to eq(["ada@example.org"])
      expect(notification.subject).to eq("Funder inquiry from Ada Lovelace")
      [confirmation.text_part, confirmation.html_part].each do |part|
        expect(part.body.decoded).to include("Hi Ada,")
        expect(part.body.decoded).not_to include(valid_params[:message])
      end
      [notification.text_part, notification.html_part].each do |part|
        expect(part.body.decoded).to include("/for/funders", "newsletter_1", valid_params[:message])
      end

      expect(response).to redirect_to(funders_path(anchor: "talk-to-us"))
      follow_redirect!
      expect(response.body).to include("We sent a confirmation to your inbox.")
      expect(response.body).not_to include('id="funder_inquiry_message"')
      get funders_path
      expect(response.body).to include('id="funder_inquiry_message"')
    end

    it "rejects an overlong email without mailing a truncated address" do
      expect do
        post funder_inquiry_path, params: valid_params.merge(email: "#{"a" * 246}@example.org")
      end.not_to have_enqueued_mail(FunderInquiryMailer)

      expect(flash[:funder_form_error]).to include("field" => "email")
      expect(MarketingInquiry.count).to eq(0)
    end

    it "keeps a valid ref in the form on arrival and after a validation error" do
      get funders_path(ref: "Spring_1")
      expect(Nokogiri::HTML(response.body).at_css('#talk-to-us input[name="ref"]')["value"]).to eq("spring_1")

      post funder_inquiry_path, params: valid_params.merge(ref: "Spring_1", email: "bad")
      follow_redirect!
      expect(Nokogiri::HTML(response.body).at_css('#talk-to-us input[name="ref"]')["value"]).to eq("spring_1")
    end

    it "still queues both emails if the inquiry cannot be saved" do
      allow(MarketingInquiry).to receive(:create!).and_raise(ActiveRecord::StatementInvalid)

      expect { post funder_inquiry_path, params: valid_params }
        .to have_enqueued_mail(FunderInquiryMailer, :confirmation)
        .and have_enqueued_mail(FunderInquiryMailer, :notify_team)
    end

    # On a validation error we carry the typed values back via flash so the funder isn't
    # forced to retype everything — the form repopulates from flash[:funder_form]. The error
    # itself names the field so it renders inline under that field, not as a page banner.
    it "rejects an invalid email without sending mail, and carries the values back for prefill" do
      expect do
        post funder_inquiry_path, params: { email: "not-an-email", name: "Ada", message: "Interested in regranting." }
      end.not_to have_enqueued_mail(FunderInquiryMailer)
      expect(MarketingInquiry.count).to eq(0)

      expect(response).to redirect_to(funders_path(anchor: "talk-to-us"))
      expect(flash[:funder_form_error]).to include("field" => "email")
      expect(flash[:funder_form]).to include("email" => "not-an-email", "name" => "Ada", "message" => "Interested in regranting.")
    end

    # The note is required server-side too (the textarea's `required` is only a client hint).
    # Whitespace-only counts as blank. Funders who skipped the note left the team with
    # nothing to research before replying.
    it "rejects a missing or blank message without sending mail" do
      expect do
        post funder_inquiry_path, params: { email: "funder@example.com", name: "Ada", message: "   " }
      end.not_to have_enqueued_mail(FunderInquiryMailer)
      expect(MarketingInquiry.count).to eq(0)

      expect(response).to redirect_to(funders_path(anchor: "talk-to-us"))
      expect(flash[:funder_form_error]).to eq("field" => "message", "message" => "Please tell us a bit about what you're looking to fund.")
      expect(flash[:funder_form]).to include("email" => "funder@example.com", "name" => "Ada")

      expect do
        post funder_inquiry_path, params: { email: "funder@example.com" }
      end.not_to have_enqueued_mail(FunderInquiryMailer)
      expect(MarketingInquiry.count).to eq(0)
      expect(flash[:funder_form_error]).to include("field" => "message")
    end

    # Short notes are fine, but "hi" gives the team nothing to go on. The bar is deliberately
    # low (MarketingController::FUNDER_MESSAGE_MIN_LENGTH) so a single sentence passes.
    it "asks for a bit more on a too-short note, preserving what they typed" do
      expect do
        post funder_inquiry_path, params: { email: "funder@example.com", name: "Ada", message: "hi there" }
      end.not_to have_enqueued_mail(FunderInquiryMailer)
      expect(MarketingInquiry.count).to eq(0)

      expect(flash[:funder_form_error]["message"]).to start_with("Tell us a bit more")
      expect(flash[:funder_form]).to include("message" => "hi there")

      follow_redirect!

      textarea = Nokogiri::HTML(response.body).at_css('textarea[name="message"]')
      expect(textarea.text.strip).to eq("hi there") # Rails emits a leading newline browsers drop
      expect(textarea["aria-invalid"]).to eq("true")
      expect(textarea["aria-describedby"]).to include("funder_inquiry_message_error")
      expect(response.body).to include('id="funder_inquiry_message_error"')
    end

    it "accepts a short note that meets the minimum length" do
      expect do
        post funder_inquiry_path, params: { email: "funder@example.com", message: "Grants for robotics teams", ref: "bad ref" }
      end.to have_enqueued_mail(FunderInquiryMailer, :confirmation).and have_enqueued_mail(FunderInquiryMailer, :notify_team)
      expect(MarketingInquiry.last).to have_attributes(name: nil, ref: nil)
    end

    # Anti-bot via the invisible_captcha honeypot: :subtitle is hidden from humans, so any
    # value in it marks a bot and the submission is dropped before mail is enqueued.
    it "drops bot submissions that fill the invisible_captcha honeypot" do
      expect do
        post funder_inquiry_path, params: valid_params.merge(subtitle: "i am a bot")
      end.not_to have_enqueued_mail(FunderInquiryMailer)
      expect(MarketingInquiry.count).to eq(0)
    end
  end

  # The short "Common questions" teaser on the main page links to the dedicated FAQ subpage.
  describe "FAQ teaser on the funders page" do
    before { Flipper.enable(MarketingController::COMPARISON_FAQ_FLAG) }

    it "shows the common-questions teaser and a link to the full FAQ" do
      get funders_path

      expect(response.body).to include("Common questions")
      expect(response.body).to include("How is HCB different from a donor-advised fund?")
      expect(response.body).to include(funders_faq_path)
    end
  end

  # The dedicated funder FAQ subpage: fully server-rendered, grouped Q&A with FAQPage structured
  # data, and deliberately indexable like the main funders page.
  describe "GET /for/funders/faq" do
    before { Flipper.enable(MarketingController::COMPARISON_FAQ_FLAG) }

    it "renders grouped questions and answers, server-side" do
      get funders_faq_path
      expect(Nokogiri::HTML(response.body).at_css(".marketing-nav .marketing-btn")["href"]).to eq(funders_path(anchor: "talk-to-us"))

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Funder questions, answered")
      expect(response.body).to include("How do I accept tax-deductible donations for a project that isn't a 501(c)(3)?")
      expect(response.body).to include("Through fiscal sponsorship.")
      expect(response.body).to include("Tax and deductibility") # a topic heading
    end

    it "emits FAQPage structured data covering the questions" do
      get funders_faq_path

      expect(response.body).to include('"@type":"FAQPage"')
      expect(response.body).to include("Do donor-advised funds have a payout requirement?")
    end

    it "is indexable (does not set a noindex X-Robots-Tag)" do
      get funders_faq_path

      expect(response.headers["X-Robots-Tag"]).to be_blank
    end

    it "cross-links related questions to their stable id anchor" do
      get funders_faq_path

      expect(response.body).to include('class="mk-meta__link"')
      expect(response.body).to include('href="#fiscal-sponsorship"')
      expect(response.body).to include('id="fiscal-sponsorship"') # the link target exists
    end
  end

  # The funders_landing_comparison_faq flag gates all of the above: with it off, the page falls
  # back to the original static comparison table, the FAQ teaser is hidden, and the subpage 404s.
  describe "with the funders_landing_comparison_faq flag off" do
    before { Flipper.disable(MarketingController::COMPARISON_FAQ_FLAG) }

    it "falls back to the original static comparison table and hides the FAQ teaser" do
      get funders_path

      expect(response.body).to include("Fund brand-new initiatives") # original row label
      expect(response.body).not_to include("Practical minimum to be worth it") # new table only
      expect(response.body).not_to include("Common questions") # FAQ teaser hidden
    end

    it "404s the FAQ subpage" do
      get funders_faq_path

      expect(response).to have_http_status(:not_found)
    end
  end
end
