# frozen_string_literal: true

module DonationsHelper
  include PaymentMethodsHelper

  # Examples, not a complete list. Deed is left out: it often pays through PayPal, which HCB can't accept.
  GIVING_PLATFORMS = [
    "Fidelity Charitable",
    "Schwab",
    "Vanguard Charitable",
    "Benevity",
    "CyberGrants",
    "YourCause",
  ].freeze

  CHECK_MAILING_ADDRESS = "The Hack Foundation, 8605 Santa Monica Blvd #86294, West Hollywood, CA 90069"

  EIN = "81-2908499"
  HCB_EMAIL = "hcb@hackclub.com"

  def donation_payment_processor_fee(donation = @donation, humanized: true)
    fee = donation.payout_creation_balance_stripe_fee

    return fee unless humanized

    render_money fee
  end

  # this information is visible to admins only because payouts should feel instant to the user
  def donation_payout_datetime(donation = @donation)
    date = nil
    title = nil
    if donation.deposited?
      title = "Funds available since "
      date = donation.canonical_transactions.pluck(:date).max
    elsif donation.payout.nil?
      title = "Transfer scheduled for "
      date = donation.payout_creation_queued_for
    elsif donation.payout.present?
      title = "Funds should be available from "
      date = donation.payout.arrival_date
    end

    return if date.nil? || title.nil?

    strong_tag = content_tag :strong, title
    date_tag = format_date date

    content_tag(:p) { strong_tag + date_tag }
  end

  def donation_payment_method_mention(donation = @donation, **options)
    payment_method_mention(donation, **options)
  end

  def donation_card_country_mention(donation = @donation)
    country_code = donation&.payment_method_card_country

    country_to_emoji(country_code) if country_code
  end

  def donation_fee_type(donation = @donation)
    case donation.payment_method_type
    when "card"
      brand = donation.payment_method_card_brand.humanize.capitalize
      funding = donation.payment_method_card_funding.humanize.capitalize
      return "#{brand} #{funding} card fee"
    when "ach_credit_transfer"
      "ACH / wire fee"
    else
      "Transfer fee"
    end
  end

  def donation_card_check_badge(check, donation = @donation)
    card_check_badge donation.send("payment_method_card_checks_#{check}_check")
  end

  # HCB's standard fiscal sponsorship line (https://hcb.hackclub.com/branding).
  # Hack Club's own projects aren't fiscally sponsored by it, so they get the wording the donation page footer uses for them.
  def ways_to_give_sponsorship_line(event)
    # The word joiner (U+2060) keeps "501(c)(3)" from wrapping between its brackets.
    if event.plan.is_a?(Event::Plan::HackClubAffiliate)
      "Hack Club is a 501(c)\u2060(3) nonprofit. Our registered EIN is #{EIN}."
    else
      "#{event.name} is fiscally sponsored by The Hack Foundation (d.b.a. Hack Club), a 501(c)\u2060(3) nonprofit (EIN: #{EIN})."
    end
  end

  # Every way to give to an organization, for the donation page and the "Ways to Give" PDF.
  # Each `body` speaks to the donor and says what the way is, not only who to ask: the donation page says once, above them all, to contact the organization.
  # They're kept short enough for the PDF to stay one page.
  # `tint` is written out in full so Tailwind picks the classes up; `hex` is the same color for the PDF, which has no app CSS.
  def ways_to_give(event, bank_details: false)
    reference = "#{event.name} (##{event.id})"
    ways = []

    if event.donation_page_available?
      ways << {
        key: :online, icon: "support", tint: "bg-red/10 text-red", hex: "#ec3750",
        label: "Online",
        title: "Donate online",
        body: "Pay by card or bank account, one-time or monthly. You'll get a receipt by email.",
        url: start_donation_donations_url(event),
      }
    end

    if bank_details || event.plan.account_number_enabled?
      bank_transfer = {
        key: :bank_transfer, icon: "bank-account", tint: "bg-cyan/10 text-cyan", hex: "#5bc0de",
        label: "Bank transfer",
        title: "Bank transfer (ACH or wire)",
        body: "You can send an ACH transfer or wire to #{possessive(event.name)} own account at Column N.A., one of HCB's banking partners. #{event.name} can share the account and routing numbers with you.",
        help: { label: "More about bank transfers", url: "https://help.hcb.hackclub.com/en/articles/15409993-what-is-my-account-and-routing-number-and-how-do-i-use-it" },
      }

      if bank_details
        bank_transfer[:body] = "Send an ACH transfer or wire to this account. Include the reference so the donation goes to #{event.name}."
        bank_transfer[:details] = {
          "Account holder" => "#{event.name} C/O Hack Club",
          "Bank"           => "Column N.A.",
          "Routing number" => event.routing_number,
          "Account number" => event.account_number,
          "SWIFT / BIC"    => event.bic_code.presence,
          "Reference"      => reference,
        }.compact
        # Set in monospace in the PDF, so their characters are easy to tell apart.
        bank_transfer[:codes] = ["Routing number", "Account number", "SWIFT / BIC"]
      end

      ways << bank_transfer
    end

    if event.plan.check_deposits_enabled?
      ways << {
        key: :check, icon: "cheque", tint: "bg-green/10 text-green", hex: "#33d6a6",
        label: "Check",
        title: "Check",
        body: "Make your check out to The Hack Foundation, then hand it to #{event.name} or mail it to the address below. It must be from a U.S. bank, in U.S. dollars.",
        details: { "Pay to the order of" => "The Hack Foundation", "Memo" => reference, "Mail to" => CHECK_MAILING_ADDRESS },
        help: { label: "More about checks", url: "https://help.hcb.hackclub.com/en/articles/15409994-how-do-i-receive-and-deposit-checks" },
      }
    end

    if event.plan.invoices_enabled?
      ways << {
        key: :invoice, icon: "payment-docs", tint: "bg-blue/10 text-blue", hex: "#338eda",
        label: "Invoice",
        title: "Invoice",
        body: "A payment request for a set amount, used for companies and sponsors. #{event.name} issues it through HCB with Stripe Invoicing, and you'll get it by email with a link to pay online by card or bank transfer.",
        help: { label: "More about invoices", url: "https://help.hcb.hackclub.com/en/articles/15409995-what-are-invoices-and-how-do-i-send-one" },
      }
    end

    ways << {
      key: :daf, icon: "purse", tint: "bg-orange/10 text-orange", hex: "#ff8c37",
      label: "DAF & matching",
      title: "Donor-advised funds and employer matching",
      body: safe_join(["Your gift goes to The Hack Foundation (EIN #{EIN}), with #{event.name} in any additional comments. Email the HCB Operations team (", mail_to(HCB_EMAIL), ") so they know to expect it."]),
      details: { "Recipient" => "The Hack Foundation", "Additional comments" => reference },
      items_label: "Through platforms such as", items: GIVING_PLATFORMS,
      help: { label: "More about employer matching", url: "https://help.hcb.hackclub.com/en/articles/15409997-how-does-corporate-donation-matching-work" },
    }

    ways << {
      key: :arranged, icon: "briefcase", tint: "bg-purple/10 text-purple", hex: "#a633d6",
      label: "Stock & others",
      title: "Stock, crypto, and others",
      body: "Get in touch with #{event.name} and they'll see what they can do.",
    }

    ways
  end

  # The organization's website, linked only if it's an http(s) URL.
  # The donation reply-to email is for receipts, so it's never shown here.
  def ways_to_give_contact(event)
    uri = URI.parse(event.website.to_s.strip)
    return unless uri.is_a?(URI::HTTP) && uri.host.present?

    link_to(uri.to_s.delete_prefix("https://").delete_prefix("http://").delete_suffix("/"), uri.to_s)
  rescue URI::InvalidURIError
    nil
  end

  # The organization's logo as a small PNG, inlined so the PDF renderer doesn't have to fetch anything.
  # The original can be several megabytes, and older logos are in formats Chrome can't show (like HEIC).
  # A logo that can't be resized is left out rather than failing the whole PDF.
  def ways_to_give_logo_data_uri(event)
    return unless event.logo.attached? && event.logo.variable?

    # Three times the 56pt it's printed at, cropped square the way the page crops it.
    logo = event.logo.variant(resize_to_fill: [224, 224], format: :png).processed
    "data:image/png;base64,#{Base64.strict_encode64(logo.download)}"
  rescue ActiveStorage::Error, MiniMagick::Error, ImageProcessing::Error => e
    Rails.error.report(e, handled: true, context: { event_id: event.id })
    nil
  end

  # Inline SVG, so the PDF renderer doesn't have to fetch anything.
  def ways_to_give_qr_svg(event, size: 96)
    RQRCode::QRCode.new(start_donation_donations_url(event))
                   .as_svg(module_size: 3, standalone: true, use_path: true, viewbox: true, svg_attributes: { width: size, height: size })
                   .html_safe # rubocop:disable Rails/OutputSafety -- generated by RQRCode from our own URL
  end

  # Said before someone opens a "Ways to Give" PDF that has the organization's bank details in it.
  def ways_to_give_bank_details_confirmation(event)
    message = "It has #{possessive(event.name)} account and routing numbers, so only send it to people you trust."
    message += " The account number isn't deposit-only, so anyone with it could try to debit your account. Contact HCB Operations at #{HCB_EMAIL} to make it deposit-only." if ways_to_give_bank_details_warning?(event)
    message
  end

  # Warn before sharing an account number that can also send money.
  def ways_to_give_bank_details_warning?(event)
    account_number = event.column_account_number
    account_number.present? && !account_number.deposit_only?
  end
end
