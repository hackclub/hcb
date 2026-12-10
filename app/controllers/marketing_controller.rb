# frozen_string_literal: true

# Public marketing landing pages (e.g. /for/organizations, /for/funders).
#
# These pages are intentionally outside the authenticated app shell: they skip the
# global sign-in requirement and Pundit authorization, render with the lightweight
# "marketing" layout, and are safe to index. The page bodies are fully static — the
# only dynamic behavior is the funder inquiry form, which emails the operations team.
class MarketingController < ApplicationController
  include MarketingStats

  skip_before_action :signed_in_user
  skip_before_action :redirect_to_onboarding
  skip_after_action :verify_authorized # not Pundit-managed

  invisible_captcha only: [:funder_inquiry], honeypot: :subtitle

  after_action :allow_indexing, only: [:home, :funders, :funders_faq]

  # When on, signed-out visitors to / see the HCB landing page (marketing#home) instead of
  # being sent straight to the sign-in page. /for/organizations is always reachable for previewing.
  HOME_FLAG = :hcb_landing_page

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

  # Minimum inquiry note length (after stripping). Low on purpose: a single sentence should
  # pass; it only filters out notes like "hi" that give the team nothing to go on.
  FUNDER_MESSAGE_MIN_LENGTH = 20

  # General HCB landing page for organizations (also rendered at / for signed-out
  # visitors when HOME_FLAG is on — see StaticPagesController#index).
  def home
    @stats = funder_stats
    @skip_layout_og_tags = true # page provides its own meta
  end

  def funders
    @stats = funder_stats
    @show_testimonials = Flipper.enabled?(TESTIMONIALS_FLAG, current_user)
    @show_public_grids = Flipper.enabled?(PUBLIC_GRIDS_FLAG, current_user)
    @show_comparison_faq = Flipper.enabled?(COMPARISON_FAQ_FLAG, current_user)
    @skip_layout_og_tags = true # page provides its own funder-specific meta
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
    email = params[:email].to_s.strip
    name = params[:name].to_s.strip
    message = params[:message].to_s.strip

    # Errors render inline under the offending field (see _funder_inquiry_form), not as a page
    # banner, so the funder sees exactly what to fix.
    field, error = if !email.match?(URI::MailTo::EMAIL_REGEXP)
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
      flash[:funder_form] = { "name" => name, "email" => email, "message" => message }
      return redirect_to funders_path(anchor: "talk-to-us")
    end

    FunderInquiryMailer.with(name:, email:, message:).inquiry.deliver_later

    # Log the lead so it is never lost if mail delivery later fails.
    Rails.logger.info("[funder_inquiry] new inquiry email=#{email.inspect} name=#{name.inspect}")

    # Use flash (not a query param) so a shared link never shows the confirmation card.
    flash[:funder_inquiry] = "received"
    redirect_to funders_path(anchor: "talk-to-us")
  end

  private

  def allow_indexing
    response.delete_header("X-Robots-Tag")
  end

end
