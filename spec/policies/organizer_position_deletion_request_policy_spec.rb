# frozen_string_literal: true

require "rails_helper"

RSpec.describe OrganizerPositionDeletionRequestPolicy, type: :policy do
  describe "#create?" do
    let(:event) { create(:event) }
    let(:user) { create(:user) }
    let(:target_position) { create(:organizer_position, event:, role: :member) }
    let(:opdr) { OrganizerPositionDeletionRequest.new(organizer_position: target_position) }

    subject { described_class.new(opdr, user: user).apply(:create?) }

    def file_request_for(organizer_position, **attributes)
      OrganizerPositionDeletionRequest.create!(organizer_position:, submitted_by: organizer_position.user, reason: "Leaving", **attributes)
    end

    context "as a reader" do
      let!(:own_position) { create(:organizer_position, user:, event:, role: :reader) }

      it "is allowed for their own position" do
        opdr.organizer_position = own_position

        is_expected.to eq(true)
      end

      it "is not allowed for their own position while a request for it is under review" do
        opdr.organizer_position = own_position
        file_request_for(own_position)

        is_expected.to eq(false)
      end

      it "is not allowed for another user's position" do
        is_expected.to eq(false)
      end
    end

    context "as a member" do
      let!(:own_position) { create(:organizer_position, user:, event:, role: :member) }

      before { opdr.organizer_position = own_position }

      it "is allowed for their own position" do
        is_expected.to eq(true)
      end

      it "is not allowed for their own position while a request for it is under review" do
        file_request_for(own_position)

        is_expected.to eq(false)
      end

      it "is not allowed for their own position while an open request for it is assigned" do
        file_request_for(own_position, assignee: create(:user, :make_admin))

        is_expected.to eq(false)
      end

      it "is allowed for their own position once an earlier request has been closed" do
        file_request_for(own_position, closed_at: 1.day.ago)

        is_expected.to eq(true)
      end

      it "is allowed for their own position once an earlier assigned request has been closed" do
        file_request_for(own_position, assignee: create(:user, :make_admin), closed_at: 1.day.ago)

        is_expected.to eq(true)
      end

      it "is allowed for their own position while a request for another position is under review" do
        file_request_for(target_position)

        is_expected.to eq(true)
      end

      it "is not allowed for another user's position" do
        opdr.organizer_position = target_position

        is_expected.to eq(false)
      end
    end

    context "as a manager" do
      let!(:own_position) { create(:organizer_position, user:, event:, role: :manager) }

      it "is allowed for another user's position" do
        is_expected.to eq(true)
      end

      it "is not allowed for another user's position while a request for it is under review" do
        file_request_for(target_position)

        is_expected.to eq(false)
      end

      it "is not allowed for another user's position while an open request for it is assigned" do
        file_request_for(target_position, assignee: create(:user, :make_admin))

        is_expected.to eq(false)
      end

      it "is allowed for another user's position while a request for a different position is under review" do
        file_request_for(own_position)

        is_expected.to eq(true)
      end
    end

    context "as a manager of the parent organization" do
      let(:event) { create(:event, parent: create(:event)) }

      before { create(:organizer_position, user:, event: event.parent, role: :manager) }

      it "is allowed for another user's position" do
        is_expected.to eq(true)
      end
    end

    context "as a manager of a sub-organization" do
      before { create(:organizer_position, user:, event: create(:event, parent: event), role: :manager) }

      it "is not allowed for a position in the parent organization" do
        is_expected.to eq(false)
      end
    end

    context "as an admin outside the organization" do
      let(:user) { create(:user, :make_admin) }

      it "is allowed for another user's position" do
        is_expected.to eq(true)
      end

      it "is allowed for another user's position while a request for it is under review" do
        file_request_for(target_position)

        is_expected.to eq(true)
      end
    end

    context "as an auditor outside the organization" do
      let(:user) { create(:user, :make_auditor) }

      it "is not allowed" do
        is_expected.to eq(false)
      end
    end

    context "as a user outside the organization" do
      it "is not allowed" do
        is_expected.to eq(false)
      end
    end

    context "when signed out" do
      let(:user) { nil }

      it "is not allowed" do
        is_expected.to eq(false)
      end
    end
  end
end
