# frozen_string_literal: true

require "rails_helper"

RSpec.describe PaymentPolicy, type: :policy do
  payments = ->(event) { event.tap { Flipper.enable(:payments_contractors_refresh_2026_06_26, it) } }
  payment_rules = %i[show? cancel? retry?]

  # Callers ask new? and create? about the org, and the rest about a payment.
  authz_equivalence(
    org: {
      "private"      => -> { payments.call(authz_org) },
      "demo"         => -> { payments.call(authz_org(:demo_mode)) },
      # The payments page is public on a transparent org. A payment is not.
      "transparent"  => -> { payments.call(authz_org(transparent: true)) },
      "payments off" => -> { authz_org },
    },
    asks: { "the org" => %i[new? create?], "to someone else" => payment_rules, "to the persona" => payment_rules },
  ) do |event, user|
    payment = lambda do |legal_entity|
      Payment.new(payee: Payee.new(event:, legal_entity:)).tap do
        it.association(:event).target = event
        it.association(:legal_entity).target = legal_entity
      end
    end
    records = { "the org" => event, "to someone else" => payment.call(create(:legal_entity)) }
    records["to the persona"] = payment.call(create(:legal_entity_user, user:).legal_entity) if user
    records
  end
end
