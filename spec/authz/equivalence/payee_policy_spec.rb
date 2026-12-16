# frozen_string_literal: true

require "rails_helper"

RSpec.describe PayeePolicy, type: :policy do
  payments = ->(event) { event.tap { Flipper.enable(:payments_contractors_refresh_2026_06_26, it) } }
  payee_rules = %i[new? create? update? archive? choose_legal_entity? set_legal_entity?]

  # Callers ask index? about the org, and the rest about a payee.
  authz_equivalence(
    org: {
      "private"      => -> { payments.call(authz_org) },
      "demo"         => -> { payments.call(authz_org(:demo_mode)) },
      # The payments page is public on a transparent org. Its recipients are not.
      "transparent"  => -> { payments.call(authz_org(transparent: true)) },
      "payments off" => -> { authz_org },
    },
    asks: {
      "the org"                       => %i[index?],
      "someone else, no legal entity" => payee_rules,
      "someone else, legal entity"    => payee_rules,
      "the persona, no legal entity"  => payee_rules,
      "the persona, legal entity"     => payee_rules,
    },
  ) do |event, user|
    other = create(:user).email
    records = {
      "the org"                       => event,
      "someone else, no legal entity" => Payee.new(event:, email: other),
      "someone else, legal entity"    => Payee.new(event:, email: other, legal_entity: LegalEntity.new),
    }
    if user
      records["the persona, no legal entity"] = Payee.new(event:, email: user.email)
      records["the persona, legal entity"] = Payee.new(event:, email: user.email, legal_entity: LegalEntity.new)
    end
    records
  end
end
