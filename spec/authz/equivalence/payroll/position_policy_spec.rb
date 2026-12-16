# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payroll::PositionPolicy, type: :policy do
  contractors = ->(event) { event.tap { Flipper.enable(:payments_contractors_refresh_2026_06_26, it) } }
  position_rules = %i[show? new? create? contract? review? edit? update? void_pending_contract? terminate? onboarding?]

  # Callers ask new?, create? and review? about the org, and the rest about a
  # position.
  authz_equivalence(
    org: {
      "private"                    => -> { contractors.call(authz_org) },
      "transparent"                => -> { contractors.call(authz_org(transparent: true)) },
      "demo"                       => -> { contractors.call(authz_org(:demo_mode)) },
      "financially frozen"         => -> { contractors.call(authz_org(financially_frozen: true)) },
      "contractors off"            => -> { authz_org(transparent: true) },
      # No plan has payments without contractors today. Stubbed on this org
      # only, so a rule that asks for payments instead of contractors shows.
      "no contractors on the plan" => lambda {
        contractors.call(authz_org).tap { allow(it.plan).to receive(:contractors_enabled?).and_return(false) }
      },
    },
    asks: {
      "the org"                         => %i[new? create? review?],
      "a position"                      => position_rules,
      "a position, contract signed"     => position_rules,
      "a position, contract voided"     => position_rules,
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
    # Saved, with a contract: update? and void_pending_contract? lock once every
    # party has signed, and unlock again if that contract is voided.
    with_contract = lambda do |state|
      system_user = User.find_by(email: User::SYSTEM_USER_EMAIL) || create(:user, email: User::SYSTEM_USER_EMAIL)
      allow(User).to receive(:system_user).and_return(system_user)
      create(:payroll_position, payee: create(:payee, event:)).tap do
        Contract::PayrollPosition.create!(contractable: it, include_videos: false).update_column(:aasm_state, state)
        it.association(:event).target = event
      end
    end
    records = {
      "the org"                     => event,
      "a position"                  => position.call,
      "a position, contract signed" => with_contract.call("signed"),
      "a position, contract voided" => with_contract.call("voided"),
    }
    if user
      records["the persona's position"] = position.call(legal_entity: create(:legal_entity_user, user:).legal_entity)
      records["a position the persona was sent"] = position.call(email: user.email)
    end
    records
  end
end
