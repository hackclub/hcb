# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payroll::PositionPolicy, type: :policy do
  contractors = ->(event) { event.tap { Flipper.enable(:payments_contractors_refresh_2026_06_26, it) } }
  position_rules = %i[show? new? create? contract? review? edit? update? void_pending_contract? terminate? onboarding?]

  # Callers ask new?, create? and review? about the org, and the rest about a
  # position.
  authz_equivalence(
    org: {
      "private"            => -> { contractors.call(authz_org) },
      "transparent"        => -> { contractors.call(authz_org(transparent: true)) },
      "demo"               => -> { contractors.call(authz_org(:demo_mode)) },
      "financially frozen" => -> { contractors.call(authz_org(financially_frozen: true)) },
      "contractors off"    => -> { authz_org(transparent: true) },
    },
    asks: {
      "the org"                         => %i[new? create? review?],
      "a position"                      => position_rules,
      "the persona's position"          => position_rules,
      "a position the persona was sent" => position_rules,
    },
  ) do |event, user|
    position = lambda do |email: create(:user).email, legal_entity: nil|
      payee = Payee.new(event:, email:, legal_entity:)
      Payroll::Position.new(payee:).tap do
        it.association(:event).target = event
        it.association(:legal_entity).target = legal_entity
      end
    end
    records = { "the org" => event, "a position" => position.call }
    if user
      records["the persona's position"] = position.call(legal_entity: create(:legal_entity_user, user:).legal_entity)
      records["a position the persona was sent"] = position.call(email: user.email)
    end
    records
  end
end
