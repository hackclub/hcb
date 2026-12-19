# frozen_string_literal: true

require "rails_helper"

RSpec.describe Notification::Preferences do
  let(:user) { create(:user) }
  let(:event) { create(:event) }
  let(:other_event) { create(:event) }

  before do
    create(:organizer_position, user:, event:)
    create(:organizer_position, user:, event: other_event)
  end

  def choose(frequencies, user: self.user, event: nil)
    Notification::Setting.choose!(user:, event:, frequencies:)
  end

  it "notifies by default" do
    preferences = described_class.new([user], events: [event])

    expect(preferences.notify?(user, "donation.received")).to be(true)
    expect(preferences.notify?(user, "donation.received", event:)).to be(true)
    expect(preferences.frequency(user, "donation.received", event:)).to eq("instant")
  end

  it "prefers the organization's setting, then their defaults, then the type's default" do
    choose({ "donation.received" => "off", "invoice.paid" => "off" })
    choose({ "donation.received" => "instant" }, event:)

    preferences = described_class.new([user], events: [event, other_event])

    expect(preferences.notify?(user, "donation.received", event:)).to be(true) # the organization's
    expect(preferences.notify?(user, "donation.received", event: other_event)).to be(false) # their default
    expect(preferences.notify?(user, "donation.received")).to be(false)
    expect(preferences.notify?(user, "invoice.paid", event:)).to be(false) # their default
    expect(preferences.notify?(user, "invoice.sent", event:)).to be(true) # the type's default
  end

  it "falls back to the old user columns for people who haven't saved the new settings" do
    user.update!(comment_notifications: :my_threads, monthly_follower_summary: false)

    preferences = described_class.new([user], events: [event])

    expect(preferences.notify?(user, "comment.my_threads", event:)).to be(true)
    expect(preferences.notify?(user, "comment.all_threads", event:)).to be(false)
    expect(preferences.notify?(user, "event_follow.monthly_summary", event:)).to be(false)
    expect(preferences.notify?(user, "donation.monthly_summary", event:)).to be(true)

    choose({ "comment.all_threads" => "instant" })
    expect(described_class.new([user]).notify?(user, "comment.all_threads")).to be(true)
  end

  it "falls through a stored value that isn't a frequency, so the notification is still sent" do
    Notification::Setting.new(user:, event:, config: { "donation.received" => "whenever" }).save!(validate: false)

    expect(described_class.new([user], events: [event]).notify?(user, "donation.received", event:)).to be(true)
  end

  describe "#fallback_frequency" do
    it "is their default for an organization, and the type's default otherwise" do
      choose({ "donation.received" => "off" })
      choose({ "donation.received" => "instant" }, event:)

      preferences = described_class.new([user], events: [event])

      expect(preferences.fallback_frequency(user, "donation.received", event:)).to eq("off")
      expect(preferences.fallback_frequency(user, "donation.received")).to eq("instant")
    end
  end

  describe "#recipients" do
    it "answers for a whole team from a single query" do
      teammates = create_list(:user, 3)
      teammates.each { |teammate| create(:organizer_position, user: teammate, event:) }
      choose({ "donation.received" => "off" }, user: teammates.first)
      choose({ "donation.received" => "off" }, user: teammates.second, event:)
      choose({ "invoice.paid" => "off" }, user: teammates.third, event:)
      users = [user, *teammates].each(&:reload)

      queries = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| queries << payload[:sql] unless payload[:name] == "SCHEMA" }
      recipients = described_class.new(users, events: [event]).recipients("donation.received", event:)
      ActiveSupport::Notifications.unsubscribe(subscriber)

      expect(recipients).to contain_exactly(user, teammates.third)
      expect(queries.size).to eq(1)
    end
  end

  it "refuses to answer for people or organizations whose settings it didn't load" do
    preferences = described_class.new([user], events: [event])

    expect { preferences.notify?(create(:user), "donation.received") }.to raise_error(ArgumentError, /weren't loaded/)
    expect { preferences.notify?(user, "donation.received", event: other_event) }.to raise_error(ArgumentError, /weren't loaded/)
    expect { preferences.notify?(user, "donation.nope") }.to raise_error(ArgumentError, /unknown notification type/)
  end

  it "loads every organization's settings when asked for all of them" do
    choose({ "donation.received" => "off" }, event: other_event)

    preferences = described_class.new([user], events: :all)

    expect(preferences.notify?(user, "donation.received", event: other_event)).to be(false)
    expect(preferences.notify?(user, "donation.received", event:)).to be(true)
    expect(preferences.setting(user, other_event)).to be_customized
    expect(preferences.setting(user, event)).to be_nil
  end

  describe "User#notify? and Notification.recipients" do
    it "apply the same rules" do
      choose({ "donation.received" => "off" }, event:)

      expect(user.notify?("donation.received", event:)).to be(false)
      expect(user.notify?("donation.received", event: other_event)).to be(true)
      expect(user.notify?("donation.received")).to be(true)
      expect(Notification.recipients("donation.received", User.where(id: user.id), event:)).to be_empty
      expect(Notification.recipients("donation.received", [user], event: other_event)).to eq([user])
      expect(Notification.recipients("donation.received", [user])).to eq([user])
    end
  end
end
