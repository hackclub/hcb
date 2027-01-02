# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Non-admin PostHog privacy masking", type: :request do
  let(:organizer) do
    create(
      :user,
      full_name: "Grace Hopper",
      email: "grace.organizer@example.com",
      phone_number: "+14155550199"
    ).tap { |user| user.update_column(:phone_number_verified, true) }
  end
  let(:event) { create(:event, is_public: false) }
  let!(:organizer_position) { create(:organizer_position, event:, user: organizer, role: :manager) }

  before do
    user_session = create(
      :user_session,
      user: organizer,
      verified: true,
      expiration_at: 1.hour.from_now
    )
    user_session.update_column(:ip, "203.0.113.42")

    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(user_session)
    allow_any_instance_of(Donation).to receive(:create_stripe_payment_intent).and_return(true)
    allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
  end

  def doc
    Nokogiri::HTML5(response.body)
  end

  def unmasked(value, root: doc)
    showing = root.css("body, body *").presence || root.css("*")
    matches = showing.select do |element|
      own_text = element.children.select(&:text?).map(&:text).join
      own_text.include?(value) || element.attribute_nodes.any? { |attribute| attribute.value.include?(value) }
    end
    raise ArgumentError, "#{value} isn't in the rendered HTML" if matches.empty?

    matches.reject { |element| excluded?(element) || masked?(element) }
  end

  def masked?(element) = element.matches?(".ph-mask, .ph-mask *")

  def excluded?(element) = element.matches?(".ph-no-capture, .ph-no-capture *")

  def all_excluded?(value, root: doc)
    showing = root.css("body, body *").presence || root.css("*")
    matches = showing.select do |element|
      own_text = element.children.select(&:text?).map(&:text).join
      own_text.include?(value) || element.attribute_nodes.any? { |attribute| attribute.value.include?(value) }
    end
    raise ArgumentError, "#{value} isn't in the rendered HTML" if matches.empty?

    matches.all? { |element| excluded?(element) }
  end

  describe "application shell and user menu" do
    it "masks tooltips, flash, shared popover header, and user menu name while excluding user email" do
      get root_path

      expect(response).to have_http_status(:ok)
      expect(doc.at_css("#tooltip-container.ph-mask")).to be_present
      expect(doc.at_css("#flash-container.ph-mask")).to be_present
      expect(doc.at_css("#shared_popover_title.ph-mask")).to be_present
      expect(doc.at_css("#shared_popover_flash.ph-mask")).to be_present

      expect(unmasked("Grace Hopper")).to be_empty
      expect(all_excluded?("grace.organizer@example.com")).to be(true)
    end

    it "wraps the winter snow canvas in a zero-sized ph-no-capture container" do
      organizer.update_column(:seasonal_themes_enabled, true)
      allow(Date).to receive(:today).and_return(Date.new(2026, 12, 24))

      get root_path

      expect(response).to have_http_status(:ok)
      snow = doc.at_css("[data-react-class='holiday/Snow']")
      expect(snow).to be_present
      expect(snow.classes).to include("ph-no-capture")
      expect(snow["style"]).to include("width:0")
      expect(snow["style"]).to include("height:0")
      expect(snow["style"]).to include("z-index:99999")
      expect(snow["style"]).not_to include("width:100%")
      expect(snow["style"]).not_to include("height:100%")
    end
  end

  describe "donations overview and donation partials" do
    it "masks donor names and excludes donor emails on the organization donations page" do
      create(
        :donation,
        event:,
        name: "Alan Turing",
        email: "alan.donor@example.com",
        amount: 5_000,
        aasm_state: "deposited"
      )
      RecurringDonation.create!(
        event:,
        name: "Ada Lovelace",
        email: "ada.recurring@example.com",
        amount: 2_500,
        stripe_status: "active",
        stripe_subscription_id: "sub_test_privacy_1",
        stripe_customer_id: "cus_test_privacy_1"
      )

      get event_donation_overview_path(event)

      expect(response).to have_http_status(:ok)
      expect(unmasked("Alan Turing")).to be_empty
      expect(unmasked("Ada Lovelace")).to be_empty
      expect(all_excluded?("alan.donor@example.com")).to be(true)
      expect(all_excluded?("ada.recurring@example.com")).to be(true)
    end

    it "masks donor names in public recent and top donor widgets" do
      donor = Struct.new(:name, :amount, :donated_at).new("Margaret Hamilton", 10_000, 1.hour.ago)

      recent_html = ApplicationController.render(
        partial: "donations/recent_donors",
        locals: { recent_donors: [donor] }
      )
      expect(unmasked("Margaret Hamilton", root: Nokogiri::HTML5.fragment(recent_html))).to be_empty

      top_html = ApplicationController.render(
        partial: "donations/top_donors",
        locals: { top_donors: [donor] }
      )
      expect(unmasked("Margaret Hamilton", root: Nokogiri::HTML5.fragment(top_html))).to be_empty
    end
  end

  describe "team page" do
    let(:teammate) do
      create(
        :user,
        full_name: "Katherine Johnson",
        email: "katherine.team@example.com",
        phone_number: "+14155550177"
      )
    end
    let(:invitee) { create(:user, full_name: "Mary Jackson", email: "mary.invite@example.com") }

    before do
      create(:organizer_position, event:, user: teammate, role: :member)
      create(:organizer_position_invite, event:, user: invitee, sender: organizer)
    end

    it "masks member names and excludes emails on the grid view" do
      get event_team_path(event)

      expect(response).to have_http_status(:ok)
      expect(unmasked("Katherine Johnson")).to be_empty
      expect(all_excluded?("katherine.team@example.com")).to be(true)
      expect(all_excluded?("mary.invite@example.com")).to be(true)
    end

    it "masks member names and excludes emails on the list view" do
      get event_team_path(event, view: "list")

      expect(response).to have_http_status(:ok)
      expect(unmasked(teammate.initial_name)).to be_empty
      expect(all_excluded?("katherine.team@example.com")).to be(true)
      expect(all_excluded?("mary.invite@example.com")).to be(true)
    end
  end

  describe "contacts (sponsors)" do
    let!(:sponsor) do
      create(
        :sponsor,
        event:,
        name: "Bletchley Labs",
        contact_email: "billing@bletchley.example.com",
        address_line1: "742 Evergreen Terrace",
        address_city: "Springfield",
        address_state: "IL",
        address_postal_code: "62704",
        address_country: "US"
      )
    end

    it "masks sponsor names and excludes sponsor emails on the contacts index" do
      get event_contacts_path(event)

      expect(response).to have_http_status(:ok)
      expect(unmasked("Bletchley Labs")).to be_empty
      expect(all_excluded?("billing@bletchley.example.com")).to be(true)
    end

    it "masks sponsor name and excludes email and address on the sponsor detail page" do
      get sponsor_path(sponsor)

      expect(response).to have_http_status(:ok)
      expect(unmasked("Bletchley Labs")).to be_empty
      expect(all_excluded?("billing@bletchley.example.com")).to be(true)
      expect(all_excluded?("742 Evergreen Terrace")).to be(true)
    end
  end

  describe "payees, payments, comments, and contractors" do
    let(:payee) do
      create(
        :payee,
        event:,
        display_name: "Dorothy Vaughan",
        email: "dorothy.payee@example.com"
      )
    end

    before do
      allow_any_instance_of(Event).to receive_messages(payments_enabled?: true, contractors_enabled?: true)
    end

    it "masks payee names and excludes emails in the payee picker" do
      payee

      get event_payees_path(event)

      expect(response).to have_http_status(:ok)
      expect(unmasked("Dorothy Vaughan")).to be_empty
      expect(all_excluded?("dorothy.payee@example.com")).to be(true)
    end

    it "masks recipient name, purpose, and comments while excluding email on a payment page" do
      payment = create(
        :payment,
        payee:,
        creator: organizer,
        purpose: "Private robotics consulting invoice"
      )
      create(:comment, commentable: payment, user: organizer, content: "Private receipt details for Bob")

      get payment_path(payment)

      expect(response).to have_http_status(:ok)
      expect(unmasked("Dorothy Vaughan")).to be_empty
      expect(unmasked("Private robotics consulting invoice")).to be_empty
      expect(unmasked("Private receipt details for Bob")).to be_empty
      expect(all_excluded?("dorothy.payee@example.com")).to be(true)
    end

    it "masks contractor names and descriptions and excludes emails on contractors index and show" do
      position = create(
        :payroll_position,
        payee:,
        description: "Confidential hardware prototyping"
      )

      get event_contractors_path(event)
      expect(response).to have_http_status(:ok)
      expect(unmasked("Dorothy Vaughan")).to be_empty
      expect(unmasked("Confidential hardware prototyping")).to be_empty
      expect(all_excluded?("dorothy.payee@example.com")).to be(true)

      get payroll_position_path(position)
      expect(response).to have_http_status(:ok)
      expect(unmasked("Dorothy Vaughan")).to be_empty
      expect(unmasked("Confidential hardware prototyping")).to be_empty
      expect(all_excluded?("dorothy.payee@example.com")).to be(true)
    end
  end

  describe "account security and sessions" do
    it "excludes verified phone number and session IP addresses" do
      get settings_security_path

      expect(response).to have_http_status(:ok)
      expect(all_excluded?("203.0.113.42")).to be(true)
      expect(all_excluded?(Phonelib.parse(organizer.phone_number).international)).to be(true)
    end
  end

  describe "reimbursement report timeline", versioning: true do
    it "excludes the memos of added, edited, and removed expenses" do
      report = create(:reimbursement_report, user: organizer, event:)
      report.update!(aasm_state: :submitted)
      expense = create(:reimbursement_expense, report:, memo: "Flight to Boston")
      expense.update!(memo: "Train to Boston")
      expense.destroy

      get reimbursement_report_path(report)

      expect(response).to have_http_status(:ok)
      timeline = doc.at_css(".comments")
      expect(timeline.text.squish).to include("added expense", "edited expense", "removed expense")
      expect(unmasked("Flight to Boston", root: timeline)).to be_empty
      expect(unmasked("Train to Boston", root: timeline)).to be_empty
    end
  end

  describe "application summary and audit log" do
    it "excludes the personal information card in an application summary" do
      applicant = create(
        :user,
        full_name: "Radia Perlman",
        email: "radia.applicant@example.com",
        phone_number: "+14155550133",
        birthday: Date.new(2010, 5, 14)
      )
      application = create(
        :event_application,
        user: applicant,
        address_line1: "1600 Amphitheatre Pkwy",
        address_city: "Mountain View",
        address_state: "CA",
        address_postal_code: "94043",
        address_country: "US",
        cosigner_email: "parent.perlman@example.com"
      )

      html = ApplicationController.render(
        partial: "event/applications/summary",
        assigns: { application: },
        locals: { application: }
      )
      parsed = Nokogiri::HTML5.fragment(html)

      [
        "Radia Perlman",
        "radia.applicant@example.com",
        applicant.phone_number,
        "1600 Amphitheatre Pkwy",
        "parent.perlman@example.com",
      ].each do |value|
        expect(all_excluded?(value, root: parsed)).to be(true)
      end
    end

    it "excludes the audit log list from session replay" do
      html = ApplicationController.render(
        partial: "application/audit_log",
        locals: { versions: organizer.versions }
      )
      parsed = Nokogiri::HTML5.fragment(html)

      expect(parsed.at_css("ul.list-reset.ph-no-capture")).to be_present
    end
  end
end
