# frozen_string_literal: true

# The emails people can turn on or off, and what each person chose.
#
# - Notification::Type lists the notifications that can be configured.
# - Notification::Setting stores what someone changed: for all their
#   organizations, or for one of them.
# - Notification::Preferences answers "should this person be notified?" for
#   one or many people.
#
# Anything not listed in Notification::Type is always sent.
module Notification
  # How often a notification is delivered. Stored as strings so more (a daily
  # or weekly digest, say) can be added later without a data migration.
  FREQUENCIES = [
    INSTANT = "instant", # as it happens
    OFF = "off"
  ].freeze

  def self.table_name_prefix
    "notification_"
  end

  # Every notification that can be configured, in the order the settings page lists them
  def self.types = Type::ALL.values

  # The users among `users` to notify right now about `type`. `event` is the
  # organization the notification is about, so their settings for it apply.
  def self.recipients(type, users, event: nil)
    Preferences.new(users, events: [event].compact).recipients(type, event:)
  end
end
