# frozen_string_literal: true

require "rails_helper"

RSpec.describe Notification::Type do
  it "gives every type a unique key, a category and copy for the settings page" do
    expect(Notification.types.map(&:key)).to eq(Notification.types.map(&:key).uniq)

    Notification.types.each do |type|
      expect(type.key).to match(/\A[a-z_]+\.[a-z_]+\z/)
      expect(described_class::CATEGORIES).to have_key(type.category)
      expect(type.name).to be_present
      expect(type.description).to be_present
    end
  end

  # A type that nothing asks about would be a switch that does nothing.
  it "is checked somewhere in the app for every type it lists" do
    sources = Rails.root.glob("app/{mailers,models,jobs,services,controllers}/**/*.rb")
                   .reject { |path| path.to_s.end_with?("app/models/notification/type.rb") }
                   .map(&:read).join

    Notification.types.each do |type|
      expect(sources).to include(%("#{type.key}")), "nothing checks #{type.key}"
    end
  end

  describe ".[]" do
    it "finds a type by string, symbol or itself" do
      type = described_class["donation.received"]

      expect(described_class[:"donation.received"]).to be(type)
      expect(described_class[type]).to be(type)
    end

    it "raises for a type that doesn't exist, rather than treating it as off or on" do
      expect { described_class["donation.recieved"] }.to raise_error(ArgumentError, /unknown notification type/)
    end
  end

  describe "#default_for" do
    it "is on for someone who never changed anything" do
      user = create(:user)

      Notification.types.each do |type|
        expect(type.default_for(user)).to eq(Notification::INSTANT), "#{type.key} should default to on"
      end
    end

    it "carries over the comment setting from before notification settings existed" do
      my_threads, all_threads = described_class["comment.my_threads"], described_class["comment.all_threads"]

      user = create(:user, comment_notifications: :all_threads)
      expect([my_threads.default_for(user), all_threads.default_for(user)]).to eq(%w[instant instant])

      user = create(:user, comment_notifications: :my_threads)
      expect([my_threads.default_for(user), all_threads.default_for(user)]).to eq(%w[instant off])

      user = create(:user, comment_notifications: :no_threads)
      expect([my_threads.default_for(user), all_threads.default_for(user)]).to eq(%w[off off])
    end

    it "carries over the monthly summary settings from before notification settings existed" do
      user = create(:user, monthly_donation_summary: false, monthly_follower_summary: true)

      expect(described_class["donation.monthly_summary"].default_for(user)).to eq(Notification::OFF)
      expect(described_class["event_follow.monthly_summary"].default_for(user)).to eq(Notification::INSTANT)

      # The summary mailers only ever picked users with the column set to true
      user.update_columns(monthly_follower_summary: nil)
      expect(described_class["event_follow.monthly_summary"].default_for(user)).to eq(Notification::OFF)
    end
  end
end
