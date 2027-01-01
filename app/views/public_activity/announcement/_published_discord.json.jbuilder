# frozen_string_literal: true

# locals: (activity:, p:)

# If the announcement was deleted before this renders, it raises and
# Discord::ProcessNotificationJob falls back to the feed partial's tombstone.
announcement = activity.trackable
event = announcement.event
# Announcement::MonthlyJob publishes with no one signed in, so there's no owner.
publisher = activity.owner&.name || "HCB"

json.embed do
  json.description "#{publisher} published the announcement #{Discord.link_to(announcement.title, announcement_url(announcement))} on #{Discord.link_to(event.name, event_url(event))}"
end

json.components [Discord.button_to("Read announcement", announcement_url(announcement))]
