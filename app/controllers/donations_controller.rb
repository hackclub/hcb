# frozen_string_literal: true

require "csv"

class DonationsController < ApplicationController
  include SetEvent
  include DonationPageSetup
  include DonationRedirect
  include Rails::Pagination
  include TurnstileProtection

  skip_verify_authorized only: [:finish_donation, :finished, :qr_code, :jwks]
  skip_before_action :signed_in_user, only: [:start_donation, :make_donation, :finish_donation, :finished, :qr_code, :jwks]
  before_action :set_donation, only: [:show, :update, :receipt]
  before_action :set_event, only: [:start_donation, :make_donation, :qr_code, :export, :export_donors]
  before_action :check_dark_param
  before_action :check_background_param
  before_action :hide_seasonal_decorations
  skip_before_action :redirect_to_onboarding

  before_action only: [:start_donation, :make_donation] do
    @force_posthog = true
  end

  # Donation completion URLs embed an unauthenticated bearer `url_hash` in the
  # path; never send those URLs or page snapshots to PostHog.
  before_action only: [:finish_donation, :finished] do
    @disable_posthog = true
  end

  before_action do
    if (request&.env&.[]("HTTP_ACCEPT_LANGUAGE") && !request&.env&.[]("HTTP_ACCEPT_LANGUAGE")&.include?("-US")) || !@event&.country_US?
      @international = true
    end
  end

  # Rationale: the session doesn't work inside iframes (because of third-party cookies)
  skip_before_action :verify_authenticity_token, only: [:start_donation, :make_donation, :finish_donation]

  before_action :allow_iframe_embedding, only: [:start_donation, :make_donation, :finish_donation]

  permissions_policy do |p|
    # Allow stripe.js to wrap PaymentRequest in non-safari browsers.
    p.payment    :self
    # Allow embedded donation pages to be fullscreened
    p.fullscreen :self
  end

  # Saving a Donation mints a Stripe PaymentIntent, which is what card testers
  # are after: script this form and you get a fresh intent to burn stolen card
  # numbers against. Require a solved Turnstile challenge before we create
  # anything on Stripe.
  turnstile_protect only: [:make_donation], action: TurnstileService::DONATION_ACTION

  # GET /donations/1
  def show
    authorize! @donation
    @hcb_code = HcbCode.find_or_create_by(hcb_code: @donation.hcb_code)
    redirect_to hcb_code_path(@hcb_code.hashid)
  end

  def receipt
    authorize! @donation

    respond_to do |format|
      format.pdf do
        send_data CloudflareBrowserRun.pdf(render_to_string(formats: :pdf, layout: false)),
                  filename: "Donation receipt #{@donation.public_id}.pdf",
                  type: "application/pdf", disposition: "attachment"
      end
    end
  end

  def start_donation
    return unless build_donation_page!(event: @event, params:, request:)

    if @event.show_top_donors
      donor_summary = Struct.new(:name, :amount)
      donations = @event.donations
                        .left_joins(:recurring_donation)
                        .succeeded_and_not_refunded
                        .tax_deductible
                        .where("COALESCE(recurring_donations.email, donations.email) <> ''")

      # Aggregate per donor in SQL: total amount + the id of each group's most
      # recent donation. This returns at most 10 rows instead of loading every
      # donation for the org into memory.
      totals = donations
               .where(anonymous: false)
               .group(Arel.sql("COALESCE(recurring_donations.email, donations.email)"))
               .order(Arel.sql("SUM(donations.amount) DESC"))
               .limit(10)
               .pluck(
                 Arel.sql("SUM(donations.amount)"),
                 Arel.sql("(ARRAY_AGG(donations.id ORDER BY COALESCE(donations.in_transit_at, donations.created_at) DESC))[1]")
               )

      # Load only the ~10 representative donations to resolve display names
      # (which depend on the associated recurring donation).
      representatives = Donation.includes(:recurring_donation)
                                .where(id: totals.map(&:last))
                                .index_by(&:id)

      @top_donors = totals.map do |total, representative_id|
        donor_summary.new(representatives[representative_id].name, total)
      end

      @top_donors = [] if @top_donors.size < 3
    end

    if @event.show_recent_donors
      @recent_donors = @event.donations.includes(:recurring_donation).succeeded_and_not_refunded.tax_deductible.order(created_at: :desc).limit(8).to_a
      if @recent_donors.size < 8
        @recent_donors = []
      end
    end

    authorize! @donation
    @hide_flash = true

    render "donations/start_donation"
  end

  def make_donation
    d_params = donation_params
    d_params[:amount] = Monetize.parse(donation_params[:amount]).cents

    if d_params[:fee_covered] == "1" && @event.config.cover_donation_fees
      d_params[:amount] = (d_params[:amount] / (1 - @event.revenue_fee)).ceil
    end

    if d_params[:name] == "Test User" || d_params[:email].to_s.strip.downcase.ends_with?("@yopmail.com")
      skip_verify_authorized!
      redirect_to root_path and return
    end

    d_params[:ip_address] = request.remote_ip
    d_params[:user_agent] = request.user_agent

    tax_deductible = d_params[:goods].nil? || d_params[:goods] == "0"

    @donation = Donation.new(d_params.except(:goods).merge({ tax_deductible: }))
    @donation.event = @event

    authorize! @donation

    if @donation.save
      remember_donor_for_redirect(@donation)
      redirect_to finish_donation_donations_path(@event, @donation.url_hash, background: @background)
    else
      @top_donors = []
      @recent_donors = []

      render :start_donation, status: :unprocessable_content
    end
  end

  def finish_donation
    @donation = Donation.find_by!(url_hash: params["donation"])

    # We don't use set_event here to prevent a UI vulnerability where a user could create a donation on one org and make it look like another org by changing the slug
    # https://github.com/hackclub/hcb/issues/3197
    @event = @donation.event

    if @donation.status == "succeeded"
      flash[:info] = "You tried to access the payment page for a donation that’s already been sent."
      redirect_to start_donation_donations_path(@event)
    end

    if cookies[:donation_dark]
      cookies.delete(:donation_dark)
    end
  end

  def finished
    @donation = Donation.find_by!(url_hash: params[:donation])
    @event = @donation.event

    # An organization can send its donors to its own page instead of this one
    redirect_donor_to_organization(@donation)
  end

  # The public key that organizations verify their donation redirect tokens with
  def jwks
    expires_in 1.hour, public: true
    render json: Donation::RedirectToken.jwks
  end

  def qr_code
    qrcode = RQRCode::QRCode.new(start_donation_donations_url(@event))

    png = qrcode.as_png(
      bit_depth: 1,
      border_modules: 2,
      color_mode: ChunkyPNG::COLOR_GRAYSCALE,
      color: "black",
      fill: "white",
      module_px_size: 6,
      size: 300
    )

    send_data png, filename: "#{@event.name} Donate.png",
      type: "image/png", disposition: "inline"
  end

  def refund
    @donation = Donation.find(params[:id])

    authorize! @donation

    if @donation.canonical_transactions.any?
      ::DonationService::Refund.new(donation_id: @donation.id, amount: Monetize.parse(params[:amount]).cents, refunded_by: current_user).run
      redirect_to ledger_item_path(@donation.ledger_item), flash: { success: "The refund process has been queued for this donation." }
    else
      Donation::RefundJob.set(wait: 1.day).perform_later(@donation, Monetize.parse(params[:amount]).cents, current_user)
      redirect_to ledger_item_path(@donation.ledger_item), flash: { success: "This donation hasn't settled, it's being queued to refund when it settles." }
    end
  end

  def export
    authorize! @event.donations.build

    respond_to do |format|
      format.csv do
        stream_file(DonationService::Export::Csv.new(event_id: @event.id).run, filename: "donations.csv", type: "text/csv")
      end
      format.json do
        stream_file(DonationService::Export::Json.new(event_id: @event.id).run, filename: "donations.json", type: "application/json")
      end
    end
  end

  def export_donors
    authorize! @event.donations.build

    respond_to do |format|
      format.csv do
        stream_file(DonationService::Export::Donors::Csv.new(event_id: @event.id).run, filename: "donors.csv", type: "text/csv")
      end
    end
  end

  def update
    authorize! @donation
    @hcb_code = HcbCode.find_or_create_by(hcb_code: @donation.hcb_code)

    permitted = [:anonymous, :name]
    permitted << :email if allowed_to?(:update_email?, @donation)

    if @donation.update_donor_details(params.require(:donation).permit(*permitted))
      if params[:resend_receipt] == "1" && allowed_to?(:resend_receipt?, @donation)
        if @donation.receipt_resendable?
          @donation.send_receipt!
          redirect_to hcb_code_path(@hcb_code.hashid), flash: { success: "Edited the donor's details and resent their receipt to #{@donation.email}." }
        else
          redirect_to hcb_code_path(@hcb_code.hashid), flash: { error: "Edited the donor's details, but this donation's receipt can't be resent." }
        end
        return
      end

      redirect_to hcb_code_path(@hcb_code.hashid), flash: { success: "Edited the donor's details." }
    else
      redirect_to hcb_code_path(@hcb_code.hashid), flash: { error: @donation.errors.full_messages.to_sentence }
    end
  end

  private

  def allow_iframe_embedding
    override_x_frame_options(SecureHeaders::OPT_OUT)
    override_content_security_policy_directives(frame_ancestors: %w[*])
  end

  # The donation page hides flashes and the form sits in a Turbo frame, so put
  # the error on the form the way a failed save does — and keep what they'd
  # already typed, since re-rendering the frame otherwise empties it.
  def turnstile_failed
    return unless build_donation_page!(event: @event, params:, request:)

    @donation.assign_attributes(resubmitted_donation_attributes)
    @donation.errors.add(:base, TurnstileProtection::FAILURE_MESSAGE)
    # The POST carries no tier, and the tier picker renders *instead of* the
    # form — which would swallow the error. Show the form.
    @show_tiers = false
    @top_donors = []
    @recent_donors = []
    @hide_flash = true

    render :start_donation, status: :unprocessable_content
  end

  # Deliberately not `donation_params`: that one requires the key, so a bot's
  # bare POST would raise here. The amount also arrives as dollars.
  def resubmitted_donation_attributes
    submitted = params[:donation]
    return {} unless submitted.is_a?(ActionController::Parameters)

    attributes = submitted.permit(:name, :email, :message, :anonymous, :amount).to_h
    attributes.merge("amount" => (Monetize.parse(attributes["amount"]).cents if attributes["amount"].present?))
  end

  def set_donation
    @donation = Donation.find(params[:id])
  end

  def donation_params
    params.require(:donation).permit(:email, :name, :amount, :message, :anonymous, :goods, :fee_covered, :referrer, :utm_source, :utm_medium, :utm_campaign, :utm_term, :utm_content)
  end

end
