# frozen_string_literal: true

module Notification
  # A kind of notification someone can turn on or off, named "<model>.<subtype>".
  #
  # To make another email configurable: add it here, then have its mailer pick
  # recipients with `team_notification_emails` (or `Notification.recipients` /
  # `User#notify?`). Emails people must not miss (security, failed transfers,
  # anything that needs them to act) don't belong here.
  class Type
    attr_reader :key, :name, :description

    # `default` is what someone who never changed this setting gets. `legacy`
    # reads their answer from the user columns that held it before
    # Notification::Setting existed, which nothing writes to anymore.
    def initialize(key:, name:, description: nil, default: INSTANT, legacy: nil)
      raise ArgumentError, "unknown frequency #{default.inspect}" unless FREQUENCIES.include?(default)

      @key = key
      @name = name
      @description = description
      @default = default
      @legacy = legacy
    end

    def default_for(user)
      return @default if @legacy.nil?

      @legacy.call(user) ? INSTANT : OFF
    end

    def to_s = key

    # In the order the settings page lists them. `description` is only for
    # what the name doesn't already say.
    ALL = [
      new(
        key: "comment.my_threads",
        name: "Comments on your threads",
        description: "Transactions and reports that are yours, that you’ve commented on, or that mention you.",
        legacy: ->(user) { !user.no_threads? }
      ),
      new(
        key: "comment.all_threads",
        name: "Comments on every thread",
        description: "Every transaction in your organizations, even ones you aren’t part of.",
        legacy: ->(user) { user.all_threads? }
      ),
      new(key: "donation.received", name: "New donations"),
      new(key: "donation.goal_reached", name: "Donation goal reached"),
      new(
        key: "donation.monthly_summary",
        name: "Monthly donation summary",
        legacy: ->(user) { user.monthly_donation_summary == true }
      ),
      new(key: "invoice.sent", name: "Invoice sent", description: "Only managers get these."),
      new(key: "invoice.paid", name: "Invoice paid"),
      new(key: "organizer_position.joined", name: "New team members"),
      new(
        key: "event_follow.monthly_summary",
        name: "Monthly follower summary",
        legacy: ->(user) { user.monthly_follower_summary == true }
      ),
    ].index_by(&:key).freeze

    # Accepts a Type too, so callers can pass along whichever they were given
    def self.[](key)
      return key if key.is_a?(Type)

      ALL.fetch(key.to_s) { raise ArgumentError, "unknown notification type #{key.inspect}" }
    end

    def self.exists?(key) = ALL.key?(key.to_s)

  end
end
