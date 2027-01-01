# frozen_string_literal: true

require "rails_helper"

# Pages whose rule is separate from the policy's show?: who opens them, and
# that each asks its own rule.
RSpec.describe "Authorization matrix: page rules", type: :request do
  org_members = %i[reader member manager parent_reader parent_member parent_manager]
  staff = %i[auditor admin]

  def card_in(event) = create(:stripe_card, :with_stripe_id, event:)

  describe "GET /stripe_cards/:id" do
    role_matrix(interface: :web, allowed: org_members + staff,
                authorizes: ->(_event) { [:view_card_page?, @card] }) do |_user, event|
      get stripe_card_path(@card = card_in(event))
    end
  end

  describe "GET /api/v4/cards/:id" do
    role_matrix(interface: :v4, allowed: org_members,
                authorizes: ->(_event) { [:view_card_page?, @card] }) do |user, event|
      get api_v4_stripe_card_path((@card = card_in(event)).public_id), headers: authz_v4_headers(user)
    end
  end

  # Everyone but staff is sent to the grant, and only if they may open it.
  describe "GET /stripe_cards/:id for a grant's card" do
    role_matrix(interface: :web, allowed: org_members + staff, allowed_redirect: /\A\/grants\//,
                org: -> { authz_org(:with_positive_balance) },
                personas: %i[outsider reader manager],
                authorizes: ->(_event) { [:view_grant_page?, @grant] }) do |_user, event|
      @grant = create(:card_grant, event:)
      @grant.update!(stripe_card: card_in(event))
      get stripe_card_path(@grant.stripe_card)
    end
  end

  describe "GET /stripe_cards/personalization_designs/:id" do
    role_matrix(interface: :web, allowed: staff,
                authorizes: ->(_event) { [:view_design_page?, @design] }) do |_user, event|
      @design = StripeCard::PersonalizationDesign.new(event:, color: "black", stripe_name: "Blue", stripe_status: "active")
      @design.logo.attach(io: Rails.root.join("public/favicon-32x32.png").open, filename: "logo.png", content_type: "image/png")
      @design.save!
      get stripe_cards_personalization_design_path(@design)
    end
  end

  describe "GET /g_suites/:id" do
    role_matrix(interface: :web, allowed: org_members + staff,
                authorizes: ->(_event) { [:view_page?, @g_suite] }) do |_user, event|
      get g_suite_path(@g_suite = create(:g_suite, event:))
    end
  end

  describe "GET /documents/:id" do
    role_matrix(interface: :web, allowed: staff,
                authorizes: ->(_event) { [:view_page?, @document] }) do |_user, event|
      @document = Document.new(event:, name: "Agreement", user: create(:user))
      @document.file.attach(io: StringIO.new("hi"), filename: "a.txt", content_type: "text/plain")
      @document.save!
      get document_path(@document)
    end
  end

  describe "GET /recurring_donations/:url_hash" do
    role_matrix(interface: :web, allowed: AuthorizationMatrix::PERSONAS,
                authorizes: ->(_event) { [:donor_link?, @donation] }) do |_user, event|
      @donation = RecurringDonation.create!(event:, name: "Jane", email: "jane@example.com", amount: 10_00, stripe_subscription_id: "sub_test",
                                            stripe_current_period_end: 1.month.from_now, stripe_customer_id: "cus_test", stripe_status: "active", last4: "1111")
      get recurring_donation_path(@donation.url_hash)
    end
  end

  # Once a contract is signed, its page links to the org's page for the position.
  describe "GET /contract/parties/:id/completed, if show? let everyone in" do
    before { allow_any_instance_of(Payroll::PositionPolicy).to receive(:show?).and_return(true) }

    it "links the position only for whoever can open its page" do
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
      event = create(:event)
      %i[payments_contractors_refresh_2026_06_26 contractors_2026_12_29].each { Flipper.enable(it, event) }
      position = create(:payroll_position, payee: create(:payee, event:))
      party = Contract::PayrollPosition.create!(contractable: position, include_videos: false).parties.create!(role: :organizer, external_email: "organizer@example.com")

      { authz_position_user(event, :reader) => true, create(:user) => false }.each do |user, linked|
        authz_sign_in(user)
        get completed_contract_party_path(party)
        expect(response).to have_http_status(:ok)
        expect(response.body.include?(payroll_position_path(position))).to be(linked)
      end
    end
  end

  # These follow the card page's rule, whatever show? comes to mean.
  describe "links to a card's page, if show? let everyone in" do
    before { allow_any_instance_of(StripeCardPolicy).to receive(:show?).and_return(true) }

    let(:event) { create(:event) }
    let(:card) { card_in(event) }
    let(:reader) { authz_position_user(event, :reader) }
    let(:outsider) { create(:user) }

    it "keeps search results to whoever can open the card" do
      expect(SearchService::Authorizer.new([card], reader).run).to eq([card])
      expect(SearchService::Authorizer.new([card], outsider).run).to be_empty
    end

    it "keeps comment links to whoever can open the card" do
      render_as = ->(current_user) { MarkdownService.instance.render("http://#{Rails.application.default_url_options.fetch(:host, "localhost")}/stripe_cards/#{card.id}", current_user:) }

      expect(render_as.call(reader)).to include("card (#{card.user.first_name})")
      expect(render_as.call(outsider)).not_to include(card.user.first_name)
    end
  end
end
