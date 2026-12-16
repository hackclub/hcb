# frozen_string_literal: true

module DonationsHelper
  include PaymentMethodsHelper

  WayToGive = Data.define(:key, :icon, :label, :title, :body, :tint, :hex, :details, :items, :action, :help) do
    def initialize(details: [], items: [], action: nil, help: nil, **)
      super
    end

    def wide?
      details.any? || items.any? || action.present?
    end
  end

  # Full class names (not interpolated) so Tailwind picks them up.
  WAYS_TO_GIVE_TINTS = {
    red: ["bg-red/10 text-red", "#ec3750"],
    cyan: ["bg-cyan/10 text-cyan", "#5bc0de"],
    blue: ["bg-blue/10 text-blue", "#338eda"],
    green: ["bg-green/10 text-green", "#33d6a6"],
    orange: ["bg-orange/10 text-orange", "#ff8c37"],
    purple: ["bg-purple/10 text-purple", "#a633d6"],
  }.freeze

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

  # HCB Help Center articles, linked from the donation page.
  WAYS_TO_GIVE_HELP_ARTICLES = {
    bank_transfer: ["More about bank transfers", "https://help.hcb.hackclub.com/en/articles/15409993-what-is-my-account-and-routing-number-and-how-do-i-use-it"],
    check: ["More about checks", "https://help.hcb.hackclub.com/en/articles/15409994-how-do-i-receive-and-deposit-checks"],
    invoice: ["More about invoices", "https://help.hcb.hackclub.com/en/articles/15409995-what-are-invoices-and-how-do-i-send-one"],
    daf: ["More about employer matching", "https://help.hcb.hackclub.com/en/articles/15409997-how-does-corporate-donation-matching-work"],
  }.freeze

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
  def ways_to_give_sponsorship_line(event)
    # The word joiner (U+2060) keeps "501(c)(3)" from wrapping between its brackets.
    "#{event.name} is fiscally sponsored by The Hack Foundation (d.b.a. Hack Club), a 501(c)\u2060(3) nonprofit (EIN: #{EIN})."
  end

  def ways_to_give_reference(event)
    "#{event.name} (##{event.id})"
  end

  def ways_to_give(event, bank_details: false)
    reference = ways_to_give_reference(event)
    ways = []

    if event.donation_page_available?
      ways << way_to_give(:online, :red,
                          icon: "support",
                          label: "Online",
                          title: "Donate online",
                          body: "Pay by card or bank account, one-time or monthly. You'll get a receipt by email.",
                          action: { label: "Donate now", url: start_donation_donations_url(event) })
    end

    if bank_details
      details = [
        ["Account holder", "The Hack Foundation"],
        ["Bank", "Column N.A."],
        ["Routing number", event.routing_number],
        ["Account number", event.account_number],
      ]
      details << ["SWIFT / BIC", event.bic_code] if event.bic_code.present?
      details << ["Reference", reference]

      ways << way_to_give(:bank_transfer, :cyan,
                          icon: "bank-account",
                          label: "Bank transfer",
                          title: "Bank transfer (ACH or wire)",
                          body: "Send an ACH transfer or wire to this account. Include the reference so the donation goes to #{event.name}.",
                          details:)
    elsif event.plan.account_number_enabled?
      ways << way_to_give(:bank_transfer, :cyan,
                          icon: "bank-account",
                          label: "Bank transfer",
                          title: "Bank transfer (ACH or wire)",
                          body: "Ask #{event.name} for bank details to send an ACH transfer or wire.")
    end

    if event.plan.check_deposits_enabled?
      ways << way_to_give(:check, :green,
                          icon: "cheque",
                          label: "Check",
                          title: "Check",
                          body: "Give the check to #{event.name}, or mail it to the address below. Checks must be from a U.S. bank, in U.S. dollars.",
                          details: [["Pay to the order of", "The Hack Foundation"], ["Memo", reference], ["Mail to", CHECK_MAILING_ADDRESS]])
    end

    if event.plan.invoices_enabled?
      ways << way_to_give(:invoice, :blue,
                          icon: "payment-docs",
                          label: "Invoice",
                          title: "Invoice",
                          body: "For companies and sponsors. Ask #{event.name} to send you an invoice, which can be paid by card, ACH, or wire.")
    end

    ways << way_to_give(:daf, :orange,
                        icon: "purse",
                        label: "DAF & matching",
                        title: "Donor-advised funds and workplace giving",
                        body: "Give to The Hack Foundation, with #{event.name} in any additional comments. Please email the HCB Operations team so they know to expect it.",
                        items: GIVING_PLATFORMS,
                        details: [["Recipient", "The Hack Foundation"], ["EIN", EIN], ["Additional comments", reference], ["Email", HCB_EMAIL]])

    ways << way_to_give(:arranged, :purple,
                        icon: "briefcase",
                        label: "Stock & others",
                        title: "Stock, crypto, and others",
                        body: "Contact #{event.name}. They'll work with the HCB Operations team to set it up.")

    ways
  end

  # Never an organizer's personal email.
  def ways_to_give_contact(event)
    if event.donation_reply_to_email.present?
      mail_to(event.donation_reply_to_email)
    elsif (website = ways_to_give_website(event))
      link_to(website.delete_prefix("https://").delete_prefix("http://").delete_suffix("/"), website)
    end
  end

  # Inline SVG, so the PDF renderer doesn't have to fetch anything.
  def ways_to_give_qr_svg(event, size: 96)
    RQRCode::QRCode.new(start_donation_donations_url(event))
                   .as_svg(module_size: 3, standalone: true, use_path: true, viewbox: true, svg_attributes: { width: size, height: size })
                   .html_safe # rubocop:disable Rails/OutputSafety -- generated by RQRCode from our own URL
  end

  # Warn before sharing an account number that can also send money.
  def ways_to_give_bank_details_warning?(event)
    account_number = event.column_account_number
    account_number.present? && !account_number.deposit_only?
  end

  private

  # Only an http(s) URL becomes a link.
  def ways_to_give_website(event)
    uri = URI.parse(event.website.to_s.strip)
    uri.to_s if uri.is_a?(URI::HTTP) && uri.host.present?
  rescue URI::InvalidURIError
    nil
  end

  def way_to_give(key, color, **attributes)
    tint, hex = WAYS_TO_GIVE_TINTS.fetch(color)
    help_label, help_url = WAYS_TO_GIVE_HELP_ARTICLES[key]
    help = { label: help_label, url: help_url } if help_url
    WayToGive.new(key:, tint:, hex:, help:, **attributes)
  end
end
