# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillActivityEventIdsTask do
  let(:event) { create(:event) }
  let(:other_event) { create(:event) }
  let(:user) { create(:user) }

  # Skips callbacks, as rows from before `event_id` was set at create have none.
  def insert_activity(**attrs)
    id = PublicActivity::Activity.insert!({ key: "event.create", trackable_type: "Event", trackable_id: event.id, created_at: 1.year.ago, updated_at: 1.year.ago, **attrs }).first["id"]
    PublicActivity::Activity.find(id)
  end

  def run_task = described_class.collection.each { |batch| described_class.process(batch) }

  it "sets the organization on an activity that only has it as its recipient" do
    activity = insert_activity(recipient_type: "Event", recipient_id: event.id)

    expect { run_task }.not_to(change { activity.reload.updated_at })

    expect(activity.event_id).to eq(event.id)
    expect(described_class.collection.to_a).to be_empty
  end

  it "leaves every other activity alone" do
    both = insert_activity(event_id: event.id, recipient_type: "Event", recipient_id: other_event.id)
    about_a_user = insert_activity(recipient_type: "User", recipient_id: user.id)
    without_recipient = insert_activity

    run_task

    expect(both.reload.event_id).to eq(event.id)
    expect(about_a_user.reload.event_id).to be_nil
    expect(without_recipient.reload.event_id).to be_nil
  end

  it "doesn't change which activities the feeds show" do
    insert_activity(recipient_type: "Event", recipient_id: event.id)
    insert_activity(event_id: event.id)
    insert_activity(event_id: event.id, recipient_type: "Event", recipient_id: other_event.id)
    insert_activity(recipient_type: "User", recipient_id: user.id)
    create(:organizer_position, user:, event:)

    feeds = -> {
      [
        PublicActivity::Activity.for_event(event),
        PublicActivity::Activity.for_event(other_event),
        PublicActivity::Activity.for_user(user),
      ].map { |feed| feed.order(:id).ids }
    }
    before = feeds.call
    expect(before.map(&:size)).to eq([3, 1, 4])

    run_task

    expect(feeds.call).to eq(before)
  end
end
