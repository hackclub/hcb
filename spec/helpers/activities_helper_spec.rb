# frozen_string_literal: true

require "rails_helper"

RSpec.describe ActivitiesHelper, type: :helper do
  describe "#renderable_activities" do
    it "drops activities whose record was deleted, unless that kind of record can be" do
      kept = PublicActivity::Activity.create!(trackable: create(:event), key: "event.create")
      orphan = PublicActivity::Activity.create!(trackable: create(:event), key: "event.create")
      orphan.update_columns(trackable_id: 0)
      deletable = PublicActivity::Activity.create!(trackable: create(:event), key: "comment.create")
      deletable.update_columns(trackable_type: "Comment", trackable_id: 0)

      activities = PublicActivity::Activity.where(id: [kept, orphan, deletable].map(&:id)).order(:id)

      expect(helper.renderable_activities(activities)).to eq([kept, deletable])
    end
  end
end
