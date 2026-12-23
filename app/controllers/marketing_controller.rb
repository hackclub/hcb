# frozen_string_literal: true

# Public marketing landing pages (e.g. /for/funders).
#
# These pages are intentionally outside the authenticated app shell: they skip the
# global sign-in requirement and policy checks, render with the lightweight
# "marketing" layout, and are safe to index. The page bodies are fully static. The
# only dynamic behavior is the inquiry forms, which email the team.
class MarketingController < ApplicationController
  skip_before_action :signed_in_user
  skip_before_action :redirect_to_onboarding
  skip_verify_authorized

  invisible_captcha only: [:funder_inquiry, :ai_safety_inquiry], honeypot: :subtitle

  # The app default is null_session, which still runs the action on a bad token.
  # These forms send email, so refuse cross-site posts outright.
  protect_from_forgery with: :exception, only: [:funder_inquiry, :ai_safety_inquiry]

  rescue_from ActionController::InvalidAuthenticityToken do
    flash[:error] = "Your session expired. Please send your message again."
    if action_name == "funder_inquiry"
      redirect_to funders_path(ref: sanitized_ref(params[:ref]), anchor: "talk-to-us")
    else
      inquiry = params[:ai_safety_inquiry]
      source = inquiry.is_a?(ActionController::Parameters) ? inquiry[:source] : nil
      audience = inquiry.is_a?(ActionController::Parameters) ? inquiry[:audience] : nil
      redirect_to ai_safety_contact_path(audience, source:)
    end
  end

  after_action :allow_indexing, only: [:funders, :funders_faq, :ai_safety, :ai_safety_grantmakers]

  # Gates just the "Funders on HCB" testimonials section, so the page can ship while we
  # await sign-off on the funder quotes. Enable once the quotes are approved.
  TESTIMONIALS_FLAG = :funders_landing_testimonials

  # Gates the Public Grids recipient story, so it can switch on independently of the rest
  # of the page once its content is approved.
  PUBLIC_GRIDS_FLAG = :funders_landing_public_grids

  # Gates the redesigned comparison table and the funder FAQ (the on-page "Common questions" teaser
  # plus the /for/funders/faq subpage). Lets the new work ship dark and switch on when approved.
  # When off, the page falls back to the original static comparison table and the FAQ subpage 404s.
  COMPARISON_FAQ_FLAG = :funders_landing_comparison_faq

  FUNDER_STATS_CACHE_KEY = "marketing/funder_stats"

  # Minimum inquiry note length (after stripping). Low on purpose: a single sentence should
  # pass; it only filters out notes like "hi" that give the team nothing to go on.
  FUNDER_MESSAGE_MIN_LENGTH = 20

  def funders
    @ref = sanitized_ref(params[:ref])
    @stats = funder_stats
    @show_testimonials = Flipper.enabled?(TESTIMONIALS_FLAG, current_user)
    @show_public_grids = Flipper.enabled?(PUBLIC_GRIDS_FLAG, current_user)
    @show_comparison_faq = Flipper.enabled?(COMPARISON_FAQ_FLAG, current_user)
    @skip_layout_og_tags = true # page provides its own funder-specific meta

    render_with_markdown(:funders, funders_url)
  end

  # Dedicated funder FAQ subpage (the main /for/funders page links here from its short
  # "Common questions" block). Static, indexable, same marketing layout.
  def funders_faq
    # Gated: the FAQ subpage isn't reachable unless the user has the flag.
    return head :not_found unless Flipper.enabled?(COMPARISON_FAQ_FLAG, current_user)

    @stats = funder_stats # the FAQ cites live platform figures ($ moved, organizations)
    @skip_layout_og_tags = true # page provides its own funder-specific meta
  end

  def funder_inquiry
    # Bot submissions are rejected upstream by invisible_captcha (honeypot: :subtitle).
    name, email, message = inquiry_fields(params)
    message = message.first(5_000)
    ref = sanitized_ref(params[:ref])

    # Errors render inline under the offending field (see _funder_inquiry_form), not as a page
    # banner, so the funder sees exactly what to fix.
    field, error = if !valid_inquiry_email?(email)
                     ["email", "Please enter a valid email address."]
                   elsif message.blank?
                     # Without a note the team has nothing to research before replying.
                     ["message", "Please tell us a bit about what you're looking to fund."]
                   elsif message.length < FUNDER_MESSAGE_MIN_LENGTH
                     # Short is fine, but "hi" isn't enough to prepare a reply.
                     ["message", "Tell us a bit more so we can come prepared."]
                   end

    if error
      flash[:funder_form_error] = { "field" => field, "message" => error }
      # Carry the submitted values back so the form isn't cleared on the error redirect.
      # Capped so a long message can't overflow the 4 KB session cookie.
      flash[:funder_form] = {
        "name"    => truncate_for_cookie(name, max_json_bytes: 200),
        "email"   => truncate_for_cookie(email, max_json_bytes: 300),
        "message" => truncate_for_cookie(message, max_json_bytes: 1_000)
      }
      return redirect_to funders_path(ref:, anchor: "talk-to-us")
    end

    submit_inquiry(page: "funders", mailer: FunderInquiryMailer, name: name.presence, email:, audience: "funder", message:, ref:)

    # Use flash (not a query param) so a shared link never shows the confirmation card.
    flash[:funder_inquiry] = "received"
    redirect_to funders_path(anchor: "talk-to-us")
  end

  # Messages a link or modal on /for/ai-safety can prefill, by key. Only these, so a
  # link can't put arbitrary text in someone's form.
  AI_SAFETY_MESSAGES = {
    "diligence" => "Please send your due-diligence packet, including the IRS determination letter, W-9, recent Form 990s, audited financial statements, and a sample fiscal sponsorship agreement."
  }.freeze

  def ai_safety
    # Keep existing shared links, including prefilled document requests, working.
    if params[:audience] == "funder" || params[:request] == "diligence"
      query = request.query_parameters.select { |key, _| %w[ref request].include?(key) || key.start_with?("utm_") }
      return redirect_to ai_safety_grantmakers_path(query.merge(format: params[:format])), status: :moved_permanently
    end

    @audience = MarketingInquiry::AUDIENCES.key?(params[:audience]) ? params[:audience] : "team"
    render_ai_safety_guide
  end

  def ai_safety_grantmakers
    @audience = "funder"
    @message = AI_SAFETY_MESSAGES[params[:request]]
    render_ai_safety_guide
  end

  def ai_safety_inquiry
    # Bot submissions are rejected upstream by invisible_captcha (honeypot: :subtitle).
    inquiry = params[:ai_safety_inquiry]
    inquiry = {} unless inquiry.is_a?(ActionController::Parameters) # a crafted scalar would raise
    name, email, raw_message = inquiry_fields(inquiry)
    request_type = AI_SAFETY_MESSAGES.key?(inquiry[:request]) ? inquiry[:request] : nil
    request_type ||= AI_SAFETY_MESSAGES.find { |_, text| raw_message.start_with?(text) }&.first
    prefill = AI_SAFETY_MESSAGES[request_type]
    message = if prefill && !raw_message.start_with?(prefill)
                [prefill, raw_message.presence].compact.join("\n\n").first(5_000)
              else
                raw_message.first(5_000)
              end
    audience = MarketingInquiry::AUDIENCES.key?(inquiry[:audience]) ? inquiry[:audience] : nil
    source = %w[research grantmakers].include?(inquiry[:source]) ? inquiry[:source] : nil
    from_modal = inquiry[:from_modal] == "1"
    ref = sanitized_ref(inquiry[:ref])

    unless valid_inquiry_email?(email)
      if from_modal
        flash[:ai_safety_modal_error] = "Please enter a valid email address."
        flash[:ai_safety_modal_form] = {
          "name"    => truncate_for_cookie(name, max_json_bytes: 200),
          "email"   => truncate_for_cookie(email, max_json_bytes: 300),
          "message" => truncate_for_cookie(raw_message, max_json_bytes: 1_000),
          "ref"     => ref
        }
        return redirect_to ai_safety_grantmakers_path(ref:, anchor: "due-diligence")
      end

      flash[:error] = "Please enter a valid email address."
      flash[:ai_safety_error_field] = "email"
      # Carry the values back so the form isn't cleared. Cap serialized JSON byte size
      # (not raw bytes) so JSON-escaped characters like '&' can't overflow the 4 KB cookie.
      flash[:ai_safety_form] = {
        "name"     => truncate_for_cookie(name, max_json_bytes: 200),
        "email"    => truncate_for_cookie(email, max_json_bytes: 300),
        "audience" => audience,
        "message"  => truncate_for_cookie(message, max_json_bytes: 1_000),
        "ref"      => ref
      }
      return redirect_to ai_safety_contact_path(audience, source:, ref:)
    end

    source_page = source || (audience == "funder" ? "grantmakers" : "research")
    submit_inquiry(page: "ai_safety", mailer: AiSafetyInquiryMailer, name: name.presence, email:, audience:,
                   message: message.presence, ref:, mail_options: { source_page:, request_type: })

    flash[:ai_safety_inquiry] = "received"
    flash[:ai_safety_inquiry_request] = request_type if request_type
    redirect_to ai_safety_contact_path(audience, source:)
  end

  private

  def inquiry_fields(inquiry)
    name = inquiry[:name].to_s.gsub(/[[:cntrl:]]/, " ").squish.first(100)
    email = inquiry[:email].to_s.strip
    raw_message = inquiry[:message].to_s.gsub(/[^\P{Cc}\n\t]/, "").strip
    [name, email, raw_message]
  end

  def valid_inquiry_email?(email)
    # Truncating the address could send a confirmation to a different recipient.
    email.length <= 254 && email.match?(URI::MailTo::EMAIL_REGEXP)
  end

  def submit_inquiry(page:, mailer:, mail_options: {}, **attributes)
    # A failed save should still leave the team with a copy of the inquiry.
    record = Rails.error.handle(ActiveRecord::ActiveRecordError) { MarketingInquiry.create!(page:, **attributes) }

    mail = mailer.with(**attributes, **mail_options)
    mail.confirmation.deliver_later
    mail.notify_team.deliver_later

    Rails.logger.info("[#{page}_inquiry] id=#{record&.id || "none"} audience=#{attributes[:audience]} " \
                      "source=#{mail_options[:source_page]} request=#{mail_options[:request_type]} ref=#{attributes[:ref]}")
  end

  def ai_safety_contact_path(audience, source: nil, ref: nil)
    return ai_safety_grantmakers_path(ref:, anchor: "talk-to-us") if source == "grantmakers" || (source.nil? && audience == "funder")

    ai_safety_path(ref:, anchor: "talk-to-us")
  end

  def render_ai_safety_guide
    @stats = funder_stats
    @ref = sanitized_ref(params[:ref])
    @skip_layout_og_tags = true
    options = { host: Rails.application.routes.default_url_options[:host], protocol: "https" }
    @canonical_url = @audience == "funder" ? ai_safety_grantmakers_url(**options) : ai_safety_url(**options)

    render_with_markdown(:ai_safety, @canonical_url)
  end

  # Serves the page as HTML, or as Markdown at `<url>.md` for AI agents. Each
  # version points at the other in its Link header.
  def render_with_markdown(template, url)
    respond_to do |format|
      format.html do
        @agent_links = [%(<#{url}.md>; rel="alternate"; type="text/markdown")]
        render template
      end
      format.md do
        # Search engines should list the HTML page, not this copy of it.
        @agent_links = [%(<#{url}>; rel="canonical")]
        render plain: page_markdown(template, url), content_type: "text/markdown"
      end
    end
  end

  # The page's own HTML as Markdown, so the two never drift. Drops navigation, the
  # calls to action, funder logos, and forms, which mean nothing outside the page.
  def page_markdown(template, url)
    html = render_to_string(template, layout: false, formats: [:html], locals: { markdown: true })
    page = Nokogiri::HTML5.fragment(html)
    page.css(
      "script, style, nav, form, dialog, img, svg, .ais-ledger, .mk-ais-calculator, .mk-ais__reply, " \
      ".ais-button, .ais-funders, .ais-crosslink, .grant-planner"
    ).each(&:remove)
    # A project's name and its one-line description share a heading.
    page.css("summary small").each { |tagline| tagline.add_previous_sibling(": ") }

    page.css(".ais-faq > summary").each { |node| node.name = "h4" }
    page.css("summary").each { |node| node.name = "h3" }
    # ReverseMarkdown glues these together, so give them plain structure first.
    # ReverseMarkdown prefixes <details> with "#".
    page.css("details").each { |node| node.name = "div" }
    page.css("li > h3").each { |step| step.name = "strong" }
    page.css("li > p").each do |text|
      text.name = "span"
      text.add_previous_sibling(" ")
    end
    page.css("a[href^='#'], a[href^='/']").each { |link| link["href"] = URI.join(url, link["href"]).to_s }

    "Source: #{url}\n\n#{ReverseMarkdown.convert(page.to_html, unknown_tags: :bypass, github_flavored: true).strip}\n"
  end

  def sanitized_ref(raw)
    raw.to_s.downcase if raw.is_a?(String) && raw.match?(/\A[a-z0-9_-]{1,64}\z/i)
  end

  # Headline figures for the funders page, computed live and cached so the page never
  # runs heavy aggregates inline.
  #
  # TODO(stats): confirm the exact scopes/formatting with the team before launch, and
  # wire `countries` to a real source (currently a placeholder).
  def funder_stats
    Rails.cache.fetch(FUNDER_STATS_CACHE_KEY, expires_in: 12.hours) do
      {
        moved: humanized_money(CanonicalTransaction.included_in_stats.sum("ABS(amount_cents)")),
        organizations: humanized_count(Event.not_omitted.not_hidden.not_demo_mode.approved.count),
        countries: "40+", # TODO(stats): compute from a real country source
        founded: "2018",
      }
    end
  end

  # Floors to a round figure so the trailing "+" is always truthful (e.g. "$143M+").
  def humanized_money(cents)
    dollars = cents.to_i / 100

    if dollars >= 1_000_000_000
      "$#{(dollars / 100_000_000) / 10.0}B+"
    elsif dollars >= 1_000_000
      "$#{dollars / 1_000_000}M+"
    elsif dollars >= 1_000
      "$#{dollars / 1_000}K+"
    else
      "$#{dollars}"
    end
  end

  # Floors a count to two significant figures (e.g. 5_234 -> "5,200+").
  def humanized_count(count)
    return count.to_s if count < 1_000

    unit = 10**(Math.log10(count).floor - 1)
    floored = (count / unit) * unit
    "#{ActiveSupport::NumberHelper.number_to_delimited(floored)}+"
  end

  def truncate_for_cookie(text, max_json_bytes:)
    return text if text.to_json.bytesize <= max_json_bytes

    low = 0
    high = text.length
    while low < high
      mid = (low + high + 1) / 2
      if text[0, mid].to_json.bytesize <= max_json_bytes
        low = mid
      else
        high = mid - 1
      end
    end
    text[0, low]
  end

end
