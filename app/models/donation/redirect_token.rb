# frozen_string_literal: true

class Donation
  # An organization can send its donors to its own page after a successful
  # donation, in place of HCB's thank-you page. The redirect carries a JWT
  # describing the donation, signed with HCB's key so the organization's site
  # can trust it. The matching public key is served by `DonationsController#jwks`.
  #
  # The key is shared by every organization, so a site must check that `aud`
  # is its own organization's ID before believing a token.
  #
  # Deciding which browser gets redirected is the controllers' job: see the
  # DonationRedirect concern.
  class RedirectToken
    # P-384, and not the more common P-256 (ES256): the NSA's December 2026
    # guidance flags every curve but P-384 and P-521.
    ALGORITHM = "ES384"
    CURVE = "secp384r1"
    PARAM = "donation_token"
    # Fixed, and not built from the app's URL settings, because sites compare
    # it exactly: it can never change once tokens are in use.
    ISSUER = "https://hcb.hackclub.com"
    EXPIRES_IN = 1.hour
    UTM_PARAMS = %i[utm_source utm_medium utm_campaign utm_term utm_content].freeze

    class << self
      def configured?
        jwk.present?
      end

      # The public half of the signing key, as a JWK Set.
      def jwks
        { keys: [jwk&.export&.merge(alg: ALGORITHM, use: "sig")].compact }
      end

      def jwk
        pem = signing_key_pem
        return if pem.blank?

        key = OpenSSL::PKey.read(pem)
        raise ArgumentError, "DONATION_REDIRECT_SIGNING_KEY must be a #{CURVE} (P-384) EC private key" unless key.is_a?(OpenSSL::PKey::EC) && key.private? && key.group.curve_name == CURVE

        JWT::JWK.new(key)
      rescue OpenSSL::PKey::PKeyError, ArgumentError => e
        # A key that can't be read must not take the thank-you page down with it
        Rails.error.report(e)
        nil
      end

      private

      def signing_key_pem
        pem = Credentials.fetch(:DONATION_REDIRECT_SIGNING_KEY)
        # Secrets stored on a single line have their newlines escaped
        return pem.gsub('\n', "\n") if pem.present?

        # Without a key, donors stay on HCB's thank-you page. Development and
        # test get one of their own, kept in a file so that every process
        # signs with, and publishes, the same key.
        local_signing_key_pem if Rails.env.local?
      end

      def local_signing_key_pem
        path = Rails.root.join("tmp", "donation_redirect_signing_key.p384.#{Rails.env}.pem")

        unless path.exist?
          # Written elsewhere and then linked into place, so that a process
          # starting alongside this one sees a whole key or none, never half.
          draft = Pathname.new("#{path}.#{Process.pid}.#{SecureRandom.hex(4)}")
          draft.write(OpenSSL::PKey::EC.generate(CURVE).to_pem)

          begin
            File.link(draft, path)
          rescue Errno::EEXIST
            # Another process got there first; use its key
          ensure
            draft.delete
          end
        end

        path.read
      end

    end

    # @param donation [Donation, RecurringDonation]
    def initialize(donation)
      @donation = donation
      @event = donation.event
    end

    # Where to send the donor, or nil when they should see HCB's thank-you page.
    # Nothing here may break that page, so any failure means no redirect.
    def redirect_url
      destination = @event.config.donation_redirect_url
      return if destination.blank? || jwk.nil? || !paid?

      uri = URI.parse(destination)
      query = URI.decode_www_form(uri.query.to_s).reject { |name, _| name == PARAM }
      uri.query = URI.encode_www_form(query << [PARAM, token])
      uri.to_s
    rescue => e
      Rails.error.report(e)
      nil
    end

    def token
      JWT.encode(payload, jwk.signing_key, ALGORITHM, { typ: "JWT", kid: jwk.kid })
    end

    def payload
      now = Time.current

      {
        iss: ISSUER,
        aud: @event.public_id,
        iat: now.to_i,
        exp: (now + EXPIRES_IN).to_i,
        # Not a one-time value: the same donation always gets the same `jti`,
        # so a site can recognize a donation it has already counted.
        jti: monthly? ? "recurring_donor_#{@donation.hashid}" : @donation.public_id,
        organization_id: @event.public_id,
        donation_id: (@donation.public_id unless monthly?),
        # The ID this donation has in HCB's transactions API. A monthly
        # donation has none yet: its first charge is recorded later, and
        # carries `recurring_donor_id` when it is.
        transaction_id: (transaction_id unless monthly?),
        recurring_donor_id: (@donation.hashid if monthly?),
        # What the donor paid, including any fee they chose to cover
        amount_cents: @donation.amount,
        monthly: monthly?,
        goods: !@donation.tax_deductible?,
        fee_covered: @donation.fee_covered?,
        # The token travels in a URL, which ends up in logs and browser
        # history, so a donor who asked not to be named isn't.
        name: (@donation.name(show_anonymous: true) unless @donation.anonymous?),
        anonymous: @donation.anonymous?,
        **utm_params
      }
    end

    private

    def jwk
      @jwk ||= self.class.jwk
    end

    def monthly?
      @donation.is_a?(RecurringDonation)
    end

    def transaction_id
      @donation.local_hcb_code.public_id
    rescue ActiveRecord::RecordNotUnique
      # Stripe's webhook created the transaction at the same moment
      HcbCode.find_by!(hcb_code: @donation.hcb_code).public_id
    end

    # Monthly donations don't record UTM parameters
    def utm_params
      UTM_PARAMS.index_with { |param| monthly? ? nil : @donation.public_send(param).presence }
    end

    # The donor lands here straight from paying, usually before Stripe's webhook
    # has updated our record, so ask Stripe when we don't know yet. Anyone can
    # open the "finished" page of a donation they started, so this is what
    # keeps an unpaid donation from being signed.
    def paid?
      if monthly?
        # The subscription only turns active once Stripe has processed the
        # first invoice, which can trail the payment itself.
        @donation.active? || payment_succeeded?
      else
        @donation.in_transit? || @donation.deposited? || (@donation.pending? && payment_succeeded?)
      end
    end

    def payment_succeeded?
      @donation.stripe_payment_intent_id.present? &&
        StripeService::PaymentIntent.retrieve(id: @donation.stripe_payment_intent_id).status == "succeeded"
    end

  end

end
