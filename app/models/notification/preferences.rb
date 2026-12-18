# frozen_string_literal: true

module Notification
  # Answers whether people want a notification, reading everyone's settings in
  # one query. For each person and type, the first of these that is set wins:
  #
  # 1. what they chose for the organization the notification is about,
  # 2. what they chose for all their organizations,
  # 3. the type's default (Notification::Type#default_for).
  class Preferences
    # `events` are the organizations whose settings will be asked about.
    # Pass `:all` to load every organization's, for the settings page.
    def initialize(users, events: [])
      @users = users.to_a.compact.uniq
      @user_ids = @users.to_set(&:id)
      @event_ids = events == :all ? :all : events.map(&:id)

      settings = Setting.where(user_id: @user_ids.to_a)
      settings = settings.where(event_id: [nil, *@event_ids]) unless @event_ids == :all
      @settings = settings.index_by { |setting| [setting.user_id, setting.event_id] }
    end

    def frequency(user, type, event: nil)
      type = Type[type]

      setting(user, event)&.chosen_frequency(type) || fallback_frequency(user, type, event:)
    end

    # What `frequency` would be had they not changed this setting at this level
    def fallback_frequency(user, type, event: nil)
      type = Type[type]

      if event
        frequency(user, type)
      else
        type.default_for(user)
      end
    end

    # Whether to notify them right now. When digests exist, people who chose
    # one are left to the digest and get false here.
    def notify?(user, type, event: nil)
      frequency(user, type, event:) == INSTANT
    end

    def recipients(type, event: nil)
      @users.select { |user| notify?(user, type, event:) }
    end

    # Their own row for `event` (their defaults when nil), if they have one
    def setting(user, event = nil)
      # Answering for someone whose settings weren't loaded would quietly
      # ignore everything they turned off.
      raise ArgumentError, "settings for user #{user.id} weren't loaded" unless @user_ids.include?(user.id)
      raise ArgumentError, "settings for event #{event.id} weren't loaded" unless event.nil? || @event_ids == :all || @event_ids.include?(event.id)

      @settings[[user.id, event&.id]]
    end

  end
end
