# frozen_string_literal: true

require "rails_helper"

RSpec.describe EventPolicy, type: :policy do
  flags = %i[payments_contractors_refresh_2026_06_26 payroll_2025_02_13 member_subevent_creation]

  authz_equivalence org: {
    "private"                             => -> { authz_org },
    "transparent"                         => -> { authz_org(transparent: true) },
    "transparent, only a private sub-org" => -> { authz_org(transparent: true).tap { create(:event, parent: it) } },
    "demo"                                => -> { authz_org(:demo_mode) },
    "pending"                             => -> { authz_org(aasm_state: "pending") },
    "terminated"                          => -> { authz_org(plan_type: Event::Plan::Terminated) },
    "card grants, sub-orgs and flags on"  => lambda {
      authz_org(plan_type: Event::Plan::HackClubAffiliate).tap do |event|
        event.config.update!(subevent_plan: Event::Plan::Standard.name)
        flags.each { Flipper.enable(it, event) }
      end
    },
  } do |event, user|
    records = { "the org" => event }
    if user
      signed = authz_org
      create(:organizer_position, event: signed, user:, role: :manager, is_signee: true)
      records["an org the persona signed for"] = signed
    end
    records
  end
end
