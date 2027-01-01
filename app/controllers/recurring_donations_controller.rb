# frozen_string_literal: true

class RecurringDonationsController < ApplicationController
  include SetEvent
  include DonationRedirect
  include TurnstileProtection

  before_action :set_event, only: [:create, :pay, :finished]
  before_action :set_event_recurring_donation_by_url_hash, only: [:pay, :finished]
  before_action :set_recurring_donation_by_url_hash, only: [:show, :edit, :update, :cancel, :restart]

  skip_before_action :signed_in_user
  skip_before_action :redirect_to_onboarding

  # The monthly half of the donation form, gated for the same reason as the
  # one-time one: saving a RecurringDonation creates a Stripe subscription and
  # with it a PaymentIntent for card testers to work against.
  turnstile_protect only: [:create], action: TurnstileService::DONATION_ACTION

  def create
    params[:recurring_donation][:amount] = Monetize.parse(params[:recurring_donation][:amount]).cents

    if params[:recurring_donation][:fee_covered] == "1" && @event.config.cover_donation_fees
      params[:recurring_donation][:amount] = (params[:recurring_donation][:amount] / (1 - @event.revenue_fee)).ceil
    end

    tax_deductible = params[:recurring_donation][:goods].nil? || params[:recurring_donation][:goods] == "0"

    @recurring_donation = RecurringDonation.new(
      params.require(:recurring_donation).permit(:name, :email, :amount, :message, :anonymous, :fee_covered).merge(event: @event, tax_deductible:)
    )

    authorize! @recurring_donation

    if @recurring_donation.save
      remember_donor_for_redirect(@recurring_donation)
      redirect_to pay_event_recurring_donation_path(@event, @recurring_donation.url_hash)
    else
      @monthly = true
      @top_donors = []
      @recent_donors = []

      render "donations/start_donation", status: :unprocessable_content
    end
  end

  def pay
    return redirect_to start_donation_donations_path(@event) unless @recurring_donation&.incomplete?
  end

  def finished
    # An organization can send its donors to its own page instead of this one
    redirect_donor_to_organization(@recurring_donation)
  end

  def show
    # Handle the Stripe redirect after the user changes their payment method.
    if params[:setup_intent].present?
      setup_intent = retrieve_succeeded_setup_intent

      if setup_intent.nil?
        return redirect_to recurring_donation_path(@recurring_donation.url_hash), flash: { error: "We couldn't confirm a change to your payment details. Please try again." }
      elsif @recurring_donation.canceled?
        # A card form loaded before the donation was canceled can still be
        # submitted, but there's no subscription left to put the card on.
        return redirect_to recurring_donation_path(@recurring_donation.url_hash), flash: { error: "This donation has been canceled, so your payment details weren't updated." }
      else
        # This is just a UI change— the actual update is handled asynchronously in `StripeController#handle_setup_intent_succeeded`
        # Payment methods other than cards (e.g. Link) have no `card`.
        @recurring_donation.update(last4: setup_intent.payment_method.try(:card)&.last4)
        return redirect_to recurring_donation_path(@recurring_donation.url_hash), flash: { success: "Your payment details have been updated." }
      end
    end

    @event = @recurring_donation.event

    @placeholder_amount = "%.2f" % (DonationService::SuggestedAmount.new(@event, monthly: true).run / 100.0)

    # The admin recurring donations table opens this page in a popover
    # (PopoverHelper#recurring_donation_popover_data). The frame shows the
    # donor's email, so it's admin-only; everyone else gets the normal page.
    render :frame, layout: false if params[:frame].present? && turbo_frame_request? && allowed_to?(:view_donor_popover?, @recurring_donation)
  end

  def edit
    setup_intent = StripeService::SetupIntent.create(
      customer: @recurring_donation.stripe_customer_id,
      usage: "off_session",
      metadata: { recurring_donation_id: @recurring_donation.id, event_id: @recurring_donation.event.id }
    )

    @client_secret = setup_intent.client_secret
  end

  def update
    params[:recurring_donation][:amount] = Monetize.parse(params[:recurring_donation][:amount]).cents if params.dig(:recurring_donation, :amount).present?

    @recurring_donation.update(params.require(:recurring_donation).permit(:amount))

    redirect_back_or_to recurring_donation_path(@recurring_donation.url_hash), flash: { success: "Your donation has been updated." }
  end

  def cancel
    @recurring_donation.cancel!

    redirect_back_or_to recurring_donation_path(@recurring_donation.url_hash), flash: { success: "This donation has been canceled." }
  end

  def restart
    restarted = RecurringDonationService::Restart.new(@recurring_donation).run

    redirect_to recurring_donation_path(restarted.url_hash), flash: { success: "This donation has been restarted and the first month has been charged." }
  rescue RecurringDonationService::Restart::Error, ActiveRecord::RecordInvalid, Stripe::CardError, Stripe::InvalidRequestError => e
    redirect_back_or_to recurring_donation_path(@recurring_donation.url_hash), flash: { error: "This donation couldn't be restarted: #{e.message}" }
  end

  private

  # The ID and `redirect_status` in the URL can be edited by whoever opens it, so
  # ask Stripe whether this is a SetupIntent `edit` made for this donation and
  # whether it succeeded.
  def retrieve_succeeded_setup_intent
    setup_intent = StripeService::SetupIntent.retrieve(id: params[:setup_intent].to_s, expand: ["payment_method"])

    return unless setup_intent.status == "succeeded"
    return unless setup_intent.customer == @recurring_donation.stripe_customer_id
    return unless setup_intent.metadata[:recurring_donation_id] == @recurring_donation.id.to_s

    setup_intent
  rescue Stripe::InvalidRequestError # Stripe has no SetupIntent with this ID
    nil
  end

  # Mirrors the failed-save path in `create`: the donation page hides flashes
  # and the form sits in a Turbo frame, so the error belongs on the form. Keep
  # what they'd already typed, since re-rendering the frame otherwise empties
  # it.
  def turnstile_failed
    @recurring_donation = @event.recurring_donations.build(resubmitted_attributes)
    @recurring_donation.errors.add(:base, TurnstileProtection::FAILURE_MESSAGE)
    @monthly = true
    @top_donors = []
    @recent_donors = []
    @hide_flash = true

    render "donations/start_donation", status: :unprocessable_content
  end

  # A bot's POST needn't include the key at all, so don't assume it's there;
  # the amount arrives from the form as dollars.
  def resubmitted_attributes
    submitted = params[:recurring_donation]
    return {} unless submitted.is_a?(ActionController::Parameters)

    attributes = submitted.permit(:name, :email, :message, :anonymous, :amount).to_h
    attributes.merge("amount" => (Monetize.parse(attributes["amount"]).cents if attributes["amount"].present?))
  end

  def set_event_recurring_donation_by_url_hash
    @recurring_donation = @event.recurring_donations.find_by!(url_hash: params[:id])

    authorize! @recurring_donation
  end

  def set_recurring_donation_by_url_hash
    @recurring_donation = RecurringDonation.find_by!(url_hash: params[:id])

    authorize! @recurring_donation
  end

end
