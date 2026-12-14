# frozen_string_literal: true

class Donation
  # An organization can send its donors to its own page after a successful
  # donation, in place of HCB's thank-you page. The redirect carries a JWT
  # describing the donation, signed with HCB's key so the organization's site
  # can trust it. The matching public key is served by `DonationsController#jwks`.
  #
  # The key is shared by every organization, so a site must check that `aud`
  # is its own organization's ID before believing a token.
  class RedirectToken
    ALGORITHM = "ES256"
    PARAM = "donation_token"
    EXPIRES_IN = 1.hour
    UTM_PARAMS = %i[utm_source utm_medium utm_campaign utm_term utm_content].freeze

    class << self
      def configured?
        jwk.present?
      end

      # The public half of the signing key, as a JWK Set.
      def jwks
        { keys: [jwk&.export].compact }
      end

      def jwk
        return @jwk if defined?(@jwk)

        @jwk = signing_key && JWT::JWK.new(signing_key)
      end

      def reset!
        remove_instance_variable(:@jwk) if defined?(@jwk)
      end

      private

      def signing_key
        pem = Credentials.fetch(:DONATION_REDIRECT_SIGNING_KEY)
        # Secrets stored on a single line have their newlines escaped
        return OpenSSL::PKey.read(pem.gsub('\n', "\n")) if pem.present?

        # Without a key, production leaves donors on HCB's thank-you page.
        # Elsewhere a throwaway key keeps the feature usable.
        OpenSSL::PKey::EC.generate("prime256v1") unless Rails.env.production?
      end

    end

    # @param donation [Donation, RecurringDonation]
    # @param client_secret [String, nil] the PaymentIntent secret Stripe hands
    #   back when it returns the donor to us. Needed for a monthly donation.
    def initialize(donation, client_secret: nil)
      @donation = donation
      @event = donation.event
      @client_secret = client_secret.to_s
    end

    # Where to send the donor, or nil when they should see HCB's thank-you page.
    def redirect_url
      destination = @event.config.donation_redirect_url
      return if destination.blank? || !self.class.configured? || !paid?

      uri = URI.parse(destination)
      uri.query = URI.encode_www_form(URI.decode_www_form(uri.query.to_s) << [PARAM, token])
      uri.to_s
    rescue URI::InvalidURIError
      nil
    end

    def token
      JWT.encode(payload, self.class.jwk.signing_key, ALGORITHM, { kid: self.class.jwk.kid })
    end

    def payload
      now = Time.current

      {
        iss: Rails.application.routes.url_helpers.root_url,
        aud: @event.public_id,
        iat: now.to_i,
        exp: (now + EXPIRES_IN).to_i,
        # The same donation always gets the same `jti`, so a site can tell a
        # reloaded redirect from a second donation.
        jti: monthly? ? "recurring_donor_#{@donation.hashid}" : @donation.public_id,
        organization_id: @event.public_id,
        donation_id: (@donation.public_id unless monthly?),
        # The ID this donation has in HCB's transactions API. A monthly
        # donation has none yet: its first charge is recorded later, and
        # carries `recurring_donor_id` when it is.
        transaction_id: (@donation.local_hcb_code.public_id unless monthly?),
        recurring_donor_id: (@donation.hashid if monthly?),
        amount_cents: @donation.amount,
        monthly: monthly?,
        goods: !@donation.tax_deductible?,
        fee_covered: @donation.fee_covered?,
        name: @donation.name(show_anonymous: true),
        anonymous: @donation.anonymous?,
        **UTM_PARAMS.index_with { |param| @donation.try(param).presence }
      }
    end

    private

    def monthly?
      @donation.is_a?(RecurringDonation)
    end

    # The donor lands here straight from paying, usually before Stripe's webhook
    # has updated our record, so ask Stripe when we don't know yet. Anyone can
    # open the "finished" page of a donation they started, so this is what
    # keeps an unpaid donation from being signed.
    def paid?
      if monthly?
        returning_from_payment? && (@donation.active? || @donation.stripe_subscription.status == "active")
      else
        @donation.in_transit? || @donation.deposited? || (@donation.pending? && @donation.remote_donation.status == "succeeded")
      end
    rescue Stripe::StripeError
      false
    end

    # A monthly donation's "finished" page is addressed by an ID that can be
    # guessed, unlike a one-time donation's. Only the donor's own browser gets
    # the payment's secret back from Stripe, so require it before signing
    # someone's name and donation.
    def returning_from_payment?
      secret = @donation.stripe_client_secret.to_s

      secret.present? && ActiveSupport::SecurityUtils.secure_compare(secret, @client_secret)
    end

  end

end
