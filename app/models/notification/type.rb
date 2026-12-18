# frozen_string_literal: true

module Notification
  # A kind of notification someone can turn on or off, named "<model>.<subtype>".
  #
  # To make another email configurable: add it here, then have its mailer pick
  # recipients with `team_notification_emails` (or `Notification.recipients` /
  # `User#notify?`). Emails people must not miss (security, failed transfers,
  # anything that needs them to act) don't belong here.
  class Type
    CATEGORIES = {
      comments: "Comments",
      donations: "Donations",
      invoices: "Invoices",
      team: "Team",
      summaries: "Monthly summaries",
    }.freeze

    attr_reader :key, :category, :name, :description

    # `default` is what someone who never changed this setting gets. `legacy`
    # reads their answer from the user columns that held it before
    # Notification::Setting existed, which nothing writes to anymore.
    def initialize(key:, category:, name:, description:, default: INSTANT, legacy: nil)
      raise ArgumentError, "unknown category #{category.inspect}" unless CATEGORIES.key?(category)
      raise ArgumentError, "unknown frequency #{default.inspect}" unless FREQUENCIES.include?(default)

      @key = key
      @category = category
      @name = name
      @description = description
      @default = default
      @legacy = legacy
    end

    def default_for(user)
      return @default if @legacy.nil?

      @legacy.call(user) ? INSTANT : OFF
    end

    def category_name = CATEGORIES.fetch(category)

    def to_s = key

    ALL = [
      new(
        key: "comment.my_threads",
        category: :comments,
        name: "Threads you’re part of",
        description: "Comments on transactions and reports that are yours, that you’ve commented on, or that mention you.",
        legacy: ->(user) { !user.no_threads? }
      ),
      new(
        key: "comment.all_threads",
        category: :comments,
        name: "All threads in your organizations",
        description: "Comments on every transaction in your organizations, even ones you aren’t part of.",
        legacy: ->(user) { user.all_threads? }
      ),
      new(
        key: "donation.received",
        category: :donations,
        name: "New donations",
        description: "Each time someone donates to your organization."
      ),
      new(
        key: "donation.goal_reached",
        category: :donations,
        name: "Donation goal reached",
        description: "When your organization hits its donation goal."
      ),
      new(
        key: "invoice.sent",
        category: :invoices,
        name: "Invoice sent",
        description: "When someone on your team sends an invoice. Only managers get these."
      ),
      new(
        key: "invoice.paid",
        category: :invoices,
        name: "Invoice paid",
        description: "When a sponsor pays an invoice."
      ),
      new(
        key: "organizer_position.joined",
        category: :team,
        name: "New team members",
        description: "When someone accepts an invitation to join your organization."
      ),
      new(
        key: "donation.monthly_summary",
        category: :summaries,
        name: "Donation summary",
        description: "The month’s donations, and progress towards your donation goal if you’ve set one.",
        legacy: ->(user) { user.monthly_donation_summary == true }
      ),
      new(
        key: "event_follow.monthly_summary",
        category: :summaries,
        name: "Follower summary",
        description: "Who started following your organization this month.",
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
