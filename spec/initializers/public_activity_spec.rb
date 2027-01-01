# frozen_string_literal: true

require "rails_helper"

RSpec.describe PublicActivity::Activity do
  let(:event) { create(:event) }
  let(:other_event) { create(:event) }

  def create_activity(**attrs) = described_class.create!(key: "event.create", trackable: event, **attrs)

  describe "the organization of a new activity" do
    it "comes from the recipient when that's an organization" do
      activity = create_activity(recipient: event)

      expect(activity.reload.event_id).to eq(event.id)
      expect(activity.api_organization).to eq(event)
    end

    it "stays as given when there is one" do
      activity = create_activity(event_id: event.id, recipient: other_event)

      expect(activity.reload.event_id).to eq(event.id)
      expect(activity.api_organization).to eq(event)
    end

    it "stays empty when the recipient isn't an organization" do
      activity = create_activity(recipient: create(:user))

      expect(activity.reload.event_id).to be_nil
      expect(activity.api_organization).to be_nil
    end
  end
end
