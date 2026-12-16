# frozen_string_literal: true

require "rails_helper"

RSpec.describe EventPolicy, type: :policy do
  flags = %i[payments_contractors_refresh_2026_06_26 payroll_2025_02_13 member_subevent_creation]

  # Rows written straight to the table. A sponsor's callbacks talk to Stripe,
  # and a card grant wants a funded org and a card.
  def insert_card_grant(event)
    holder = create(:user)
    CardGrant.insert!({ event_id: event.id, user_id: holder.id, sent_by_id: holder.id, email: holder.email, amount_cents: 1_00, expiration_at: 1.year.from_now })
  end

  def insert_invoice(event)
    sponsor = Sponsor.insert!({ event_id: event.id, name: "Sponsor" }, returning: :id).rows.dig(0, 0)
    Invoice.insert!({ sponsor_id: sponsor, aasm_state: "open_v2" })
  end

  authz_equivalence org: {
    "private"                                      => -> { authz_org },
    "transparent"                                  => -> { authz_org(transparent: true) },
    # is_public defaults to true, so a private sub-org has to say so.
    "transparent, only a private sub-org"          => -> { authz_org(transparent: true).tap { create(:event, parent: it, is_public: false) } },
    "demo"                                         => -> { authz_org(:demo_mode) },
    "pending"                                      => -> { authz_org(aasm_state: "pending") },
    "terminated"                                   => -> { authz_org(plan_type: Event::Plan::Terminated) },
    "card grants, sub-orgs and flags on"           => lambda {
      authz_org(plan_type: Event::Plan::HackClubAffiliate).tap do |event|
        event.config.update!(subevent_plan: Event::Plan::Standard.name)
        flags.each { Flipper.enable(it, event) }
      end
    },
    # One flag at a time, and on transparent orgs: with every flag on the same
    # private org, a rule reading the wrong flag, or letting the public into a
    # flagged page (contractor_details?, employees?), answers the same.
    "transparent, sub-orgs on, payments flag only" => lambda {
      authz_org(transparent: true).tap do |event|
        event.config.update!(subevent_plan: Event::Plan::Standard.name)
        Flipper.enable(:payments_contractors_refresh_2026_06_26, event)
      end
    },
    "transparent, sub-orgs on, payroll flag only"  => lambda {
      authz_org(transparent: true).tap do |event|
        event.config.update!(subevent_plan: Event::Plan::Standard.name)
        Flipper.enable(:payroll_2025_02_13, event)
      end
    },
    # The branches that read the org's own rows rather than its plan.
    "private, a published announcement"            => lambda {
      authz_org.tap { Announcement.create!(event: it, author: create(:user), title: "Update", content: {}, aasm_state: "published", published_at: Time.current) }
    },
    "private, a draft announcement"                => -> { authz_org.tap { Announcement.create!(event: it, author: create(:user), title: "Update", content: {}) } },
    "transparent, donation page off"               => -> { authz_org(transparent: true, donation_page_enabled: false) },
    "transparent, cards only, an old invoice"      => -> { authz_org(transparent: true, plan_type: Event::Plan::CardsOnly).tap { insert_invoice(it) } },
    "transparent, a card grant, plan without them" => -> { authz_org(transparent: true).tap { insert_card_grant(it) } },
  } do |event, user|
    records = { "the org" => event }
    if user
      signed = authz_org
      create(:organizer_position, event: signed, user:, role: :manager, is_signee: true)
      records["an org the persona signed for"] = signed
    end
    records
  end

  # Signing is asked of the position itself. These don't depend on the org's
  # state, so they're asked once rather than on every org above.
  describe "signing for an org" do
    setup = AuthzEquivalence::Setup.new(
      records: lambda do |_event, user|
        signed = authz_org
        create(:organizer_position, event: signed, user:, role: :manager, is_signee: true)
        left = authz_org
        create(:organizer_position, event: left, user:, role: :manager, is_signee: true).destroy!

        {
          "a sub-org of an org the persona signed for" => create(:event, parent: signed, is_public: false),
          "an org the persona signed for, then left"   => left,
        }
      end
    )

    %i[outsider admin].each do |persona|
      it "answers like Pundit for #{persona}" do
        differences = authz_equivalence_differences(PunditLegacy::EventPolicy, described_class, persona:, setup:, surfaces: %i[web v4_admin])
        expect(differences).to be_empty, AuthzEquivalence.report(differences)
      end
    end
  end

  # Real plans switch most features together (transfers, contractors and
  # reimbursements are on or off as one), so a rule reading the wrong feature
  # answers the same on all of them. Here each feature is on alone, and
  # transfers with each of the two it travels with, for rules that need both.
  describe "on a plan with few features" do
    features = %w[cards invoices donations account_number transfers contractors google_workspace documentation reimbursements card_grants]
    plans = features.map { [it] } + [%w[transfers contractors], %w[transfers reimbursements]]
    setup = AuthzEquivalence::Setup.new(
      org: plans.to_h do |plan|
        ["only #{plan.to_sentence}", lambda {
          authz_org(transparent: true).tap do |event|
            Flipper.enable(:payments_contractors_refresh_2026_06_26, event)
            allow(event.plan).to receive(:features).and_return(plan)
          end
        }]
      end
    )

    %i[signed_out member manager auditor].each do |persona|
      it "answers like Pundit for #{persona.to_s.tr("_", " ")}" do
        differences = authz_equivalence_differences(PunditLegacy::EventPolicy, described_class, persona:, setup:, surfaces: %i[web v4_admin])
        expect(differences).to be_empty, AuthzEquivalence.report(differences)
      end
    end
  end

  # admin:<resource>:<level> counts only where the controller names that
  # resource (ApiAdminContext's resource:). No surface above carries one, and
  # sub_organizations? rebuilds the context to ask Event#visible_subevents.
  describe "with a resource-scoped admin token" do
    %i[admin].each do |persona|
      %w[read write].each do |level|
        { "in that resource's controller" => "comments", "anywhere else" => nil }.each do |where, resource|
          it "answers like Pundit for #{persona} with admin:comments:#{level} #{where}" do
            event = authz_org(transparent: true).tap { create(:event, parent: it, is_public: false) }
            context = authz_v4_context(authz_user(persona, event), scopes: "read write admin:comments:#{level}", resource:)

            differences = AuthzEquivalence.rules(PunditLegacy::EventPolicy).filter_map do |rule|
              pundit = AuthzEquivalence.outcome { PunditLegacy::EventPolicy.new(context, event).public_send(rule) }
              authz = AuthzEquivalence.outcome { described_class.new(context, event).public_send(rule) }
              AuthzEquivalence::Difference.new(surface: :v4, record: "the org", rule:, pundit:, authz:) unless AuthzEquivalence.same?(pundit, authz)
            end

            expect(differences).to be_empty, AuthzEquivalence.report(differences)
            # Only the private sub-org makes this true, and only a token with the read level sees it.
            expect(described_class.new(context, event).sub_organizations_in_v4?).to be(resource.present? && level == "read")
          end
        end
      end
    end
  end
end
