# frozen_string_literal: true

module DonationPageSetup
  extend ActiveSupport::Concern

  def build_donation_page!(event:, params:, request:)
    unless event.donation_page_available?
      return not_found
    end

    # Handle tier lookup if tier_id is present
    if params[:tier_id].present?
      @tier = event.donation_tiers.where(published: true).find_by_hashid!(params[:tier_id]) unless params[:tier_id] == "custom"

      if @tier.nil? && params[:tier_id] != "custom"
        redirect_to start_donation_donations_path(event), flash: { error: "Donation tier could not be found." }
        return false
      end
    end

    tax_deductible = params[:goods].nil? || params[:goods] == "0"

    @tiers = event.donation_tiers.where(published: true)
    @show_tiers = event.donation_tiers_enabled? && @tiers.any?

    @donation = Donation.new(
      name: params[:name] || (allowed_to?(:view_private_details?, event) ? nil : current_user&.name),
      email: params[:email] || (allowed_to?(:view_private_details?, event) ? nil : current_user&.email),
      amount: params[:amount],
      message: params[:message],
      fee_covered: params[:fee_covered],
      event: event,
      ip_address: request.remote_ip,
      user_agent: request.user_agent,
      tax_deductible:,
      referrer: request.referrer,
      utm_source: params[:utm_source],
      utm_medium: params[:utm_medium],
      utm_campaign: params[:utm_campaign],
      utm_term: params[:utm_term],
      utm_content: params[:utm_content]
    )

    @monthly = params[:monthly].present? || (params[:tier_id].present? && params[:tier_id] != "custom")
    @skip_layout_og_tags = true

    if @monthly
      @recurring_donation = event.recurring_donations.build(
        name: params[:name],
        email: params[:email],
        amount: params[:amount],
        message: params[:message],
        fee_covered: params[:fee_covered],
        tax_deductible:
      )
    end

    @placeholder_amount = "%.2f" % (DonationService::SuggestedAmount.new(event, monthly: @monthly).run / 100.0)

    # `confirm` is opt-in, and only honored when there's nothing left for the
    # donor to type: otherwise they'd be asked to confirm a half-empty form.
    @confirm = params[:confirm].present? && donation_prefill_complete?(@monthly ? @recurring_donation : @donation)

    true
  end

  private

  # Whether a link prefilled every required field on the first page with a
  # value the form would accept. The confirm screen keeps the real inputs in the
  # page but hidden, and a browser silently refuses to submit a form whose
  # hidden input fails validation — so this has to be at least as strict as the
  # inputs' own constraints (`required`, the email pattern, the amount's
  # min/max/step).
  def donation_prefill_complete?(donation)
    # A tier fixes the amount; otherwise it comes from the link, in cents.
    amount_prefilled = @tier.present? || params[:amount].to_s.match?(/\A\d{1,8}\z/)

    donation.name.present? &&
      donation.email.to_s.match?(StripeEmailValidator::FORMAT) &&
      amount_prefilled &&
      (@tier&.amount_cents || params[:amount].to_i).between?(100, 999_999_99)
  end

  def check_dark_param
    if params[:dark].present? || cookies[:donation_dark]
      @dark = true
      cookies[:donation_dark] = true

      # The theme was already chosen before this ran (see ThemeDetection), so
      # choose it again now that the page has asked for dark mode.
      set_theme
    end
  end

  def check_background_param
    # because we're going to be injecting this value into a stylesheet,
    # we ensure that it's a hex code to prevent: https://css-tricks.com/css-security-vulnerabilities/
    @background = params[:background] unless (params[:background] =~ /\A[0-9a-fA-F]{6}\z/).nil?
  end

  def hide_seasonal_decorations
    @hide_seasonal_decorations = true
  end
end
