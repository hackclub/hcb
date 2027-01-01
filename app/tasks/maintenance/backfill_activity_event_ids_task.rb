# frozen_string_literal: true

module Maintenance
  # Sets `event_id` on activities that only name their organization as the
  # recipient, so an organization's activities can be found by that one column.
  # Activities that already have an `event_id` keep it: a transfer's is the
  # sending organization, and its recipient is the receiving one.
  #
  # Run this once the `before_create` in config/initializers/public_activity.rb
  # is deployed, since that does the same for new activities.
  #
  # Each batch is a single UPDATE that skips callbacks and leaves `updated_at`
  # alone; nothing happened to the activities today. It can't be undone, because
  # afterwards these rows look like ones that always had both columns. Nothing
  # needs it undone: the feeds already match either column.
  #
  # To check it ran, this should return 0 (in Blazer, say):
  #
  #   SELECT COUNT(*) FROM activities WHERE recipient_type = 'Event' AND event_id IS NULL
  class BackfillActivityEventIdsTask < MaintenanceTasks::Task
    def collection
      PublicActivity::Activity.where(recipient_type: "Event", event_id: nil).in_batches(of: 1000)
    end

    def process(batch)
      batch.update_all("event_id = recipient_id")
    end

  end
end
