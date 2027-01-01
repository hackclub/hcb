# frozen_string_literal: true

require "rails_helper"

RSpec.describe OrganizerPositionDeletionRequest do
  describe "#organizer_missing_receipts" do
    include_context "card locking charges"

    it "lists the organizer's card charges missing a receipt in the request's event only" do
      organizer_position = create(:organizer_position, user:, event:)
      other_event = create(:event, plan_type: Event::Plan::Standard)
      in_event = create_settled_card_charge(user:, settled_at: 2.days.ago)
      create_settled_card_charge(user:, settled_at: 1.day.ago, charge_event: other_event)
      create_settled_card_charge(user:, settled_at: 3.days.ago, uploaded_at: 2.days.ago)
      request = described_class.new(organizer_position:, submitted_by: user, reason: "Leaving")

      expect(request.organizer_missing_receipts).to contain_exactly(in_event)
    end
  end

  describe "#pending?" do
    it "is true while it's unassigned and open, or assigned" do
      admin = build_stubbed(:user)

      expect(described_class.new).to be_pending
      expect(described_class.new(assignee: admin)).to be_pending
      expect(described_class.new(assignee: admin, closed_at: Time.current)).to be_pending
      expect(described_class.new(closed_at: Time.current)).not_to be_pending
    end
  end

  describe "one open request per position" do
    let(:organizer_position) { create(:organizer_position) }

    def file_request(position = organizer_position, **) = described_class.create(organizer_position: position, submitted_by: position.user, reason: "Leaving", **)

    it "refuses a second request while one is open, assigned or not" do
      first = file_request

      [nil, create(:user, :make_admin)].each do |assignee|
        first.update!(assignee:)

        second = file_request
        expect(second).not_to be_persisted
        expect(second.errors.full_messages).to eq(["Organizer position already has an open removal request"])
      end
    end

    it "allows another once the first is closed, and one for someone else" do
      first = file_request
      expect(file_request(create(:organizer_position, event: organizer_position.event))).to be_persisted

      first.close(create(:user, :make_admin))
      expect(file_request).to be_persisted
    end

    it "doesn't block closing or reopening when two are already open" do
      first = file_request(closed_at: Time.current)
      second = file_request
      first.open

      expect(first.reload.closed_at).to be_nil
      expect(second.update(assignee: create(:user, :make_admin))).to be(true)
    end
  end
end
