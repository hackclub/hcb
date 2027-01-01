# frozen_string_literal: true

class Event
  class SyncAllToAirtableJob < ApplicationJob
    queue_as :low

    def perform
      # Get all applications that have an HCB ID. May return null so we compact.
      event_ids = ApplicationsTable.all(filter: '{HCB ID} != ""').pluck("HCB ID").compact

      Event.where(id: event_ids).in_batches(of: 100).each(&:sync_to_airtable_later_bulk)
    end

  end

end
