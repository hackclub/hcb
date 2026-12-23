# frozen_string_literal: true

require "rails_helper"

RSpec.describe UsersHelper, type: :helper do
  describe "#user_mention" do
    let_it_be(:auditor) { create(:user, :make_admin) }
    let_it_be(:mentioned_user) { create(:user) }

    before { allow(helper).to receive(:current_user).and_return(auditor) }

    # The admin tools menu (Email / Copy email / Settings) is intended for mentions
    # displayed inside posted comments, where an auditor clicks a teammate to act on them.
    it "renders the admin tools menu for an auditor viewing a mention" do
      html = helper.user_mention(mentioned_user)

      expect(html).to include('data-controller="menu"')
      expect(html).to include("Copy email")
    end

    # The same helper renders each option in the "@" mention autocomplete dropdown. There,
    # clicking an avatar must select the mention, not pop open the admin tools menu.
    it "omits the admin tools menu when disable_admin_menu is set" do
      html = helper.user_mention(mentioned_user, disable_admin_menu: true)

      expect(html).not_to include('data-controller="menu"')
      expect(html).not_to include("Copy email")
    end

    # Mentions are rendered inside links (a document card, a card charge's spender), and
    # HTML doesn't nest links: without the <template>, the browser closes the outer link at
    # the menu's first link and the menu's items land on the page, outside the menu.
    it "keeps the admin tools menu intact when the mention is inside a link" do
      allow(helper).to receive(:current_session).and_return(nil)

      page = Nokogiri::HTML5.fragment(%(<a id="outer" href="/stripe_cards/1">#{helper.user_mention(mentioned_user)}</a>))
      outer = page.at_css("#outer")
      menu = outer.at_css("template[data-menu-target='content']")

      expect(menu).to be_present
      items = page.css(".menu__content > .menu__item")
      expect(items.map { |item| item.ancestors("template").first }).to all(eq(menu)) # none spilled out

      expect(items.map { |item| item.text.strip }).to eq(["Email", "Copy email", "Impersonate", "Settings"])
      expect(items.first["href"]).to eq("mailto:#{mentioned_user.email}")
    end

    describe "impersonate menu item" do
      let_it_be(:admin) { create(:user, :make_admin) }
      let(:session) { nil }

      before do
        allow(helper).to receive(:current_user).and_return(admin)
        allow(helper).to receive(:current_session).and_return(session)
      end

      it "is shown to an admin viewing another user" do
        html = helper.user_mention(mentioned_user)

        expect(html).to include("Impersonate")
        expect(html).to include(helper.impersonate_user_path(mentioned_user.id))
      end

      # Markdown comments render mentions outside a request
      it "renders without a request" do
        allow(helper).to receive(:request).and_return(nil)

        expect(helper.user_mention(mentioned_user)).to include("Impersonate")
      end

      it "is hidden from auditors, who can't impersonate" do
        allow(helper).to receive(:current_user).and_return(create(:user, :make_auditor))

        expect(helper.user_mention(mentioned_user)).not_to include("Impersonate")
      end

      it "is hidden on the admin's own mention" do
        expect(helper.user_mention(admin)).not_to include("Impersonate")
      end

      context "when already impersonating" do
        let(:session) { build_stubbed(:user_session, user: admin, impersonated_by: create(:user, :make_admin)) }

        it "is hidden to prevent nested impersonation" do
          expect(helper.user_mention(mentioned_user)).not_to include("Impersonate")
        end
      end
    end
  end

  describe "#show_wrapped_nudge?" do
    let_it_be(:user) { create(:user) }

    before { create(:reimbursement_report, user:) }

    after do
      Flipper.disable(:bank_wrapped)
      Flipper.disable(:bank_wrapped_discoverability)
    end

    it "nudges when both bank_wrapped and bank_wrapped_discoverability are on" do
      Flipper.enable(:bank_wrapped, user)
      Flipper.enable(:bank_wrapped_discoverability, user)

      expect(helper.show_wrapped_nudge?(user)).to be(true)
    end

    # Wrapped can be live for people with the link before we advertise it.
    it "doesn't nudge with bank_wrapped alone" do
      Flipper.enable(:bank_wrapped, user)

      expect(helper.show_wrapped_nudge?(user)).to be(false)
    end

    # Never point someone at a page they can't open.
    it "doesn't nudge with bank_wrapped_discoverability alone" do
      Flipper.enable(:bank_wrapped_discoverability, user)

      expect(helper.show_wrapped_nudge?(user)).to be(false)
    end

    it "doesn't nudge someone with nothing to show" do
      other = create(:user)
      Flipper.enable(:bank_wrapped)
      Flipper.enable(:bank_wrapped_discoverability)

      expect(helper.show_wrapped_nudge?(other)).to be(false)
    end

    # Contractors can be paid through HCB without belonging to an organization.
    it "nudges a contractor who has been paid through HCB" do
      contractor = create(:user)
      payee = create(:payee, legal_entity: create(:legal_entity_user, user: contractor).legal_entity)
      create(:payment, :successful, payee:, sent_at: Time.zone.local(Metric.year, 6, 1))
      Flipper.enable(:bank_wrapped)
      Flipper.enable(:bank_wrapped_discoverability)

      expect(helper.show_wrapped_nudge?(contractor)).to be(true)
    end

    # The Payday slide only covers payments that went out this year, so don't
    # send someone to a deck without one.
    it "doesn't nudge a contractor whose only payments are pending, rejected, or from last year" do
      contractor = create(:user)
      payee = create(:payee, legal_entity: create(:legal_entity_user, user: contractor).legal_entity)
      create(:payment, payee:)
      create(:payment, payee:).tap { |p| p.update_columns(aasm_state: "rejected") }
      create(:payment, :successful, payee:, sent_at: Time.zone.local(Metric.year - 1, 6, 1))
      Flipper.enable(:bank_wrapped)
      Flipper.enable(:bank_wrapped_discoverability)

      expect(helper.show_wrapped_nudge?(contractor)).to be(false)
    end

    it "doesn't nudge when signed out" do
      Flipper.enable(:bank_wrapped)
      Flipper.enable(:bank_wrapped_discoverability)

      expect(helper.show_wrapped_nudge?(nil)).to be(false)
    end
  end

  describe "activity contact details" do
    let_it_be(:user) { create(:user, full_name: "Jane Doe") }
    let_it_be(:admin) { create(:user, :make_admin) }
    let(:own_activity) { PublicActivity::Activity.new(owner: user, recipient: user) }
    let(:admin_activity) { PublicActivity::Activity.new(owner: admin, recipient: user) }

    describe "#activity_email" do
      it "shows the full address to the user the activity is about" do
        expect(helper.activity_email("jane@example.com", activity: own_activity, viewer: user)).to eq("jane@example.com")
      end

      it "shows only the domain to anyone else" do
        expect(helper.activity_email("jane@example.com", activity: own_activity, viewer: admin)).to eq("…@example.com")
      end

      it "shows only the domain when there's no viewer, e.g. in a broadcast without a user" do
        expect(helper.activity_email("jane@example.com", activity: own_activity, viewer: nil)).to eq("…@example.com")
      end
    end

    describe "#masked_phone_number" do
      it "shows only the last four digits" do
        expect(helper.masked_phone_number("1234")).to eq("••• 1234")
      end
    end

    describe "#activity_recipient_possessive" do
      it "is 'your' for the user the activity is about" do
        expect(helper.activity_recipient_possessive(admin_activity, viewer: user)).to eq("your")
      end

      it "is 'their' when the user did it themself" do
        expect(helper.activity_recipient_possessive(own_activity, viewer: admin)).to eq("their")
      end

      it "names the user when someone else did it to them" do
        expect(helper.activity_recipient_possessive(admin_activity, viewer: admin)).to eq("Jane Doe's")
      end
    end
  end

  describe "#admin_tool" do
    include AuthorizationMatrix::Helpers

    AuthorizationMatrix::PERSONAS.each do |persona|
      [false, true].each do |override_pretend|
        it "shows the box as before for #{persona.to_s.tr("_", " ")}#{" with override_pretend" if override_pretend}" do
          user = authz_user(persona, authz_org)
          allow(helper).to receive(:current_user).and_return(user)
          shown_before = user.present? && (user.auditor? || (override_pretend && user.admin_override_pretend?))

          html = helper.capture { helper.admin_tool(override_pretend:) { "tools" } }

          expect(html.to_s.include?("admin-tools")).to eq(shown_before)
        end
      end
    end
  end
end
