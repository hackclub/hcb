# frozen_string_literal: true

require "rails_helper"

# Emails that go to an organization's whole team, which each person can turn
# off (Notification::Type). Every one of them has to keep reaching everybody
# who didn't.
RSpec.describe "Team notification emails", type: :mailer do
  include DonationSupport

  let(:event) { create(:event, name: "Scrapyard") }
  let(:other_event) { create(:event) }
  let(:manager) { create(:user, email: "manager@example.com") }
  let(:member) { create(:user, email: "member@example.com") }
  let(:muter) { create(:user, email: "muter@example.com") }

  before do
    allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
    create(:organizer_position, event:, user: manager, role: :manager)
    create(:organizer_position, event:, user: member, role: :member)
    create(:organizer_position, event:, user: muter, role: :manager)
    create(:organizer_position, event: other_event, user: muter, role: :manager)
    event.config.update!(contact_email: "team@example.com")
  end

  def choose(frequencies, user: muter, event: nil)
    Notification::Setting.choose!(user:, event:, frequencies:)
  end

  def donation
    stub_donation_payment_intent_creation
    create(:donation, event:, aasm_state: :deposited)
  end

  def invoice
    allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
    create(:invoice, sponsor: create(:sponsor, event:), creator: member, item_amount: 100_00, amount_paid: 100_00)
  end

  # [type, who gets it when nobody changed anything, the mail]
  emails = {
    "DonationMailer#notification"                => ["donation.received", :everyone, -> { DonationMailer.with(donation:).notification }],
    "DonationMailer#first_donation_notification" => ["donation.received", :everyone, -> { DonationMailer.with(donation:).first_donation_notification }],
    "EventMailer#donation_goal_reached"          => ["donation.goal_reached", :everyone, -> {
      event.create_donation_goal!(amount_cents: 100)
      EventMailer.with(event:).donation_goal_reached
    }],
    "EventMailer#monthly_donation_summary"       => ["donation.monthly_summary", :everyone, -> {
      donation
      EventMailer.with(event:).monthly_donation_summary
    }],
    "EventMailer#monthly_follower_summary"       => ["event_follow.monthly_summary", :everyone, -> {
      event.event_follows.create!(user: create(:user))
      EventMailer.with(event:).monthly_follower_summary
    }],
    "InvoiceMailer#notify_organizers_sent"       => ["invoice.sent", :managers, -> {
      InvoiceMailer.with(invoice:).notify_organizers_sent
    }],
    "InvoiceMailer#notify_organizers_paid"       => ["invoice.paid", :everyone, -> {
      InvoiceMailer.with(invoice:).notify_organizers_paid
    }],
    "OrganizerPositionInvitesMailer#accepted"    => ["organizer_position.joined", :everyone, -> {
      OrganizerPositionInvitesMailer.with(invite: create(:organizer_position_invite, :accepted, event:, user: create(:user, email: "newbie@example.com"))).accepted
    }],
  }

  it "covers every type that goes to the whole team" do
    expect(emails.values.map(&:first).uniq).to match_array(Notification.types.map(&:key) - %w[comment.my_threads comment.all_threads])
  end

  emails.each do |name, (type, audience, build)|
    describe name do
      let(:mail) { instance_exec(&build) }
      let(:unaffected) { audience == :managers ? %w[manager@example.com team@example.com] : %w[manager@example.com member@example.com team@example.com] }

      it "goes to the team and the contact email by default" do
        expect(mail.to).to match_array(unaffected + ["muter@example.com"])
      end

      it "skips someone who turned #{type} off" do
        choose({ type => "off" })

        expect(mail.to).to match_array(unaffected)
      end

      it "skips someone who turned #{type} off for this organization" do
        choose({ type => "off" }, event:)

        expect(mail.to).to match_array(unaffected)
      end

      it "still reaches someone who only turned it off for another organization, or turned off something else" do
        choose({ type => "off" }, event: other_event)
        choose((Notification.types.map(&:key) - [type]).index_with { "off" })

        expect(mail.to).to match_array(unaffected + ["muter@example.com"])
      end

      it "reaches someone who turned it off by default but on for this organization" do
        choose({ type => "off" })
        choose({ type => "instant" }, event:)

        expect(mail.to).to match_array(unaffected + ["muter@example.com"])
      end

      it "still goes to the contact email when the whole team turned it off" do
        [manager, member, muter].each { |user| choose({ type => "off" }, user:) }

        expect(mail.to).to eq(["team@example.com"])
      end

      it "isn't sent when the whole team turned it off and there's no contact email" do
        event.config.update!(contact_email: nil)
        [manager, member, muter].each { |user| choose({ type => "off" }, user:) }

        expect { mail.deliver_now }.not_to(change { ActionMailer::Base.deliveries.size })
      end

      it "links to the organization's notification settings" do
        expect(mail.body.encoded).to include(settings_notifications_url(event_id: event.slug))
      end
    end
  end

  describe "EventMailer#donation_goal_reached" do
    it "still posts the announcement when nobody wants the email" do
      event.config.update!(contact_email: nil)
      event.create_donation_goal!(amount_cents: 100)
      [manager, member, muter].each { |user| choose({ "donation.goal_reached" => "off" }, user:) }

      expect { EventMailer.with(event:).donation_goal_reached.deliver_now }.to change { event.announcements.count }.by(1)
    end
  end

  describe "the monthly summaries" do
    it "respect the setting from before notification settings existed" do
      muter.update!(monthly_donation_summary: false)
      donation

      expect(EventMailer.with(event:).monthly_donation_summary.to).to match_array(%w[manager@example.com member@example.com team@example.com])

      choose({ "donation.monthly_summary" => "instant" })
      expect(EventMailer.with(event:).monthly_donation_summary.to).to include("muter@example.com")
    end
  end

  describe "InvoiceMailer#notify_organizers_paid on a big team" do
    before { 8.times { create(:organizer_position, event:) } }

    it "only tells whoever sent the invoice" do
      expect(InvoiceMailer.with(invoice:).notify_organizers_paid.to).to eq(["member@example.com"])
    end

    # The team is still big, however many of them muted these.
    it "doesn't go back to emailing everybody because some of them turned it off" do
      choose({ "invoice.paid" => "off" }, user: manager)
      choose({ "invoice.paid" => "off" }, user: muter)

      expect(InvoiceMailer.with(invoice:).notify_organizers_paid.to).to eq(["member@example.com"])
    end

    it "tells nobody when whoever sent the invoice turned it off" do
      choose({ "invoice.paid" => "off" }, user: member, event:)

      expect { InvoiceMailer.with(invoice:).notify_organizers_paid.deliver_now }.not_to(change { ActionMailer::Base.deliveries.size })
    end
  end

  describe "emails that can't be turned off" do
    it "ignore notification settings and carry no settings link" do
      Notification.types.each { |type| choose({ type.key => "off" }, user: manager) }

      mail = EventMailer.with(event:, balance: -500).negative_balance

      expect(mail.to).to include("manager@example.com")
      expect(mail.body.encoded).not_to include("notification settings")
    end
  end
end
