# frozen_string_literal: true

# The ways a donor can give to an organization, shared by the public "Other ways
# to give" page and the downloadable "Ways to Give" PDF so the two never drift
# apart. The only difference between them is that the PDF can include the
# organization's bank details, which the organization sends to donors itself.
module WaysToGiveHelper
  # `label` is the short name for buttons and tabs, `title` the full heading.
  WayToGive = Data.define(:key, :icon, :label, :title, :body, :tint, :hex, :details, :items, :action, :help) do
    def initialize(details: [], items: [], action: nil, help: nil, **)
      super
    end

    # Cards with copyable details or a call to action take the full row on the web page.
    def wide?
      details.any? || items.any? || action.present?
    end
  end

  # Full class names (not interpolated) so Tailwind picks them up.
  TINTS = {
    red: ["bg-red/10 text-red", "#ec3750"],
    cyan: ["bg-cyan/10 text-cyan", "#5bc0de"],
    blue: ["bg-blue/10 text-blue", "#338eda"],
    green: ["bg-green/10 text-green", "#33d6a6"],
    orange: ["bg-orange/10 text-orange", "#ff8c37"],
    purple: ["bg-purple/10 text-purple", "#a633d6"],
  }.freeze

  # Gifts HCB can take but sets up by hand. Donors ask the organization, and the
  # organization brings in HCB's operations team. Donor-advised funds aren't here:
  # donors recommend those grants themselves (see the :daf way below).
  ARRANGED_GIFTS = [
    "Stock",
    "Crypto",
    "Workplace giving (like Benevity)",
    "Employer matching",
  ].freeze

  # Where donors mail checks. HCB deposits them to the organization named in the memo.
  CHECK_MAILING_ADDRESS = "The Hack Foundation, 8605 Santa Monica Blvd #86294, West Hollywood, CA 90069"

  # The legal entity donors name on a donor-advised fund grant, and where they
  # tell HCB to expect one.
  EIN = "81-2908499"
  HCB_EMAIL = "hcb@hackclub.com"

  # HCB Help Center articles, linked from the donation page. There's none yet for
  # stock or crypto, so those get the closest one, and none for donor-advised funds.
  HELP_ARTICLES = {
    bank_transfer: ["More about bank transfers", "https://help.hcb.hackclub.com/en/articles/15409993-what-is-my-account-and-routing-number-and-how-do-i-use-it"],
    check: ["More about checks", "https://help.hcb.hackclub.com/en/articles/15409994-how-do-i-receive-and-deposit-checks"],
    invoice: ["More about invoices", "https://help.hcb.hackclub.com/en/articles/15409995-what-are-invoices-and-how-do-i-send-one"],
    arranged: ["More about employer matching", "https://help.hcb.hackclub.com/en/articles/15409997-how-does-corporate-donation-matching-work"],
  }.freeze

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
      ways << way(:online, :red,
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

      ways << way(:bank_transfer, :cyan,
                  icon: "bank-account",
                  label: "Bank transfer",
                  title: "Bank transfer (ACH or wire)",
                  body: "Send an ACH transfer or wire to this account. Include the reference so the donation goes to #{event.name}.",
                  details:)
    elsif event.plan.account_number_enabled?
      ways << way(:bank_transfer, :cyan,
                  icon: "bank-account",
                  label: "Bank transfer",
                  title: "Bank transfer (ACH or wire)",
                  body: "Ask #{event.name} for bank details to send an ACH transfer or wire.")
    end

    if event.plan.check_deposits_enabled?
      ways << way(:check, :green,
                  icon: "cheque",
                  label: "Check",
                  title: "Check",
                  body: "Give the check to #{event.name}, or mail it to the address below. Checks must be from a U.S. bank, in U.S. dollars.",
                  details: [["Pay to the order of", "The Hack Foundation"], ["Memo", reference], ["Mail to", CHECK_MAILING_ADDRESS]])
    end

    if event.plan.invoices_enabled?
      ways << way(:invoice, :blue,
                  icon: "payment-docs",
                  label: "Invoice",
                  title: "Invoice",
                  body: "For companies and sponsors. Ask #{event.name} to send you an invoice, which can be paid by card, ACH, or wire.")
    end

    # The grant goes to The Hack Foundation, not the organization, so the comment
    # and the email are what tie it to the organization.
    ways << way(:daf, :orange,
                icon: "purse",
                label: "DAF",
                title: "Donor-advised fund",
                body: "Recommend a grant to The Hack Foundation, with #{event.name} in the additional comments. Please email the HCB Operations team so they know to expect it.",
                details: [["Grant recipient", "The Hack Foundation"], ["EIN", EIN], ["Additional comments", reference], ["Email", HCB_EMAIL]])

    ways << way(:arranged, :purple,
                icon: "briefcase",
                label: "Stock & more",
                title: "Stock, crypto, and more",
                body: "Contact #{event.name}. They'll set it up with the HCB Operations team.",
                items: ARRANGED_GIFTS)

    ways
  end

  # Where donors reach the organization. Never an organizer's personal email.
  def ways_to_give_contact(event)
    if event.donation_reply_to_email.present?
      mail_to(event.donation_reply_to_email)
    elsif event.website.present?
      link_to(event.website.delete_prefix("https://").delete_prefix("http://").delete_suffix("/"), event.website)
    end
  end

  # Inline SVG, so the PDF renderer doesn't have to fetch anything.
  def ways_to_give_qr_svg(event, size: 96)
    RQRCode::QRCode.new(start_donation_donations_url(event))
                   .as_svg(module_size: 3, standalone: true, use_path: true, viewbox: true, svg_attributes: { width: size, height: size })
                   .html_safe # rubocop:disable Rails/OutputSafety -- generated by RQRCode from our own URL
  end

  # Bank details stay in the PDF either way. This only decides whether the
  # organizer is warned first: an account number that can also send money is
  # riskier to hand out than a deposit-only one.
  def ways_to_give_bank_details_warning?(event)
    account_number = event.column_account_number
    account_number.present? && !account_number.deposit_only?
  end

  private

  def way(key, color, **attributes)
    tint, hex = TINTS.fetch(color)
    help_label, help_url = HELP_ARTICLES[key]
    help = { label: help_label, url: help_url } if help_url
    WayToGive.new(key:, tint:, hex:, help:, **attributes)
  end

end
