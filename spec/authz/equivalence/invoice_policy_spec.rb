# frozen_string_literal: true

require "rails_helper"

RSpec.describe InvoicePolicy, type: :policy do
  # Callers ask index? about the org's invoices, create? about the org, and the
  # rest about an invoice. Sponsors stay in memory: saving one creates a Stripe
  # customer.
  invoice_rules = %i[new? show? hosted? show_in_v4? archive? void? unarchive? manually_mark_as_paid? refund? auditor_or_reader? admin_or_manager?]
  authz_equivalence(
    org: {
      "private"     => -> { authz_org },
      "transparent" => -> { authz_org(transparent: true) },
      "unapproved"  => -> { authz_org(aasm_state: "unapproved") },
      "no invoices" => -> { authz_org(plan_type: Event::Plan::SpendOnly) },
    },
    asks: { "the org" => %i[create?], "the org's invoices" => %i[index?], "an invoice" => invoice_rules, "a new invoice" => invoice_rules },
  ) do |event|
    invoice = Invoice.new(sponsor: Sponsor.new(event:)).tap { it.association(:event).target = event }
    {
      "the org"            => event,
      "the org's invoices" => [invoice],
      "an invoice"         => invoice,
      # As built on the new page: the invoice's own org isn't loaded.
      "a new invoice"      => Invoice.new(sponsor: Sponsor.new(event:)),
    }
  end
end
