# frozen_string_literal: true

# Sends a donor to their organization's own page after a successful donation,
# when the organization has asked for that (see Donation::RedirectToken).
#
# Only the browser that made the donation is redirected, and only once, within
# the hour. Without that, every old "finished" link would forward to wherever
# the organization points today and hand out a freshly signed token to whoever
# opened it, and a monthly donation's link can be guessed.
#
# A donation form embedded on another site can't keep this cookie, so embedded
# donors see HCB's thank-you page. That is the right outcome: the redirect
# would otherwise load the organization's site inside its own embed.
module DonationRedirect
  extend ActiveSupport::Concern

  COOKIE = :donation_redirect
  WINDOW = 1.hour

  private

  # Call when a donor starts a donation.
  def remember_donor_for_redirect(donation)
    return if donation.event.config.donation_redirect_url.blank?

    cookies.encrypted[COOKIE] = { value: donation_redirect_key(donation), expires: WINDOW.from_now, httponly: true, same_site: :lax }
  end

  # Call on the "finished" page. Returns whether the donor was redirected.
  def redirect_donor_to_organization(donation)
    return false unless cookies.encrypted[COOKIE] == donation_redirect_key(donation)

    url = Donation::RedirectToken.new(donation).redirect_url
    return false if url.nil?

    cookies.delete(COOKIE)
    redirect_to url, allow_other_host: true
    true
  end

  def donation_redirect_key(donation)
    "#{donation.class.name}/#{donation.id}"
  end
end
