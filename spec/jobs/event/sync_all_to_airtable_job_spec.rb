# frozen_string_literal: true

require "rails_helper"

RSpec.describe Event::SyncAllToAirtableJob do
  it "syncs each event with an application in Airtable" do
    listed, unlisted = create_list(:event, 2)
    allow(ApplicationsTable).to receive(:all).and_return([{ "HCB ID" => listed.id }, { "HCB ID" => nil }])

    expect { described_class.perform_now }
      .to have_enqueued_job(Event::SyncToAirtableJob).on_queue("low").with(listed).exactly(:once)
    expect(Event::SyncToAirtableJob).not_to have_been_enqueued.with(unlisted)
  end
end
