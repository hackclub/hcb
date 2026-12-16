# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::InvoicePolicy, type: :policy do
  # Callers ask index? and create? about the org, and the rest about an invoice.
  # The sponsor stays in memory: saving one creates a Stripe customer.
  authz_equivalence(
    org: {
      "private"     => -> { authz_org },
      "transparent" => -> { authz_org(transparent: true) },
      "unapproved"  => -> { authz_org(aasm_state: "unapproved") },
      # create? also needs a plan with invoices.
      "no invoices" => -> { authz_org(plan_type: Event::Plan::CardsOnly) },
    },
    asks: { "the org" => %i[index? create?], "an invoice" => %i[show? unapproved?] },
  ) { |event| { "the org" => event, "an invoice" => Invoice.new(sponsor: Sponsor.new(event:)).tap { it.association(:event).target = event } } }
end
