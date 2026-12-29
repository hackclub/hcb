# frozen_string_literal: true

require "rails_helper"

RSpec.describe Announcement do
  let_it_be(:event) { create(:event) }
  let_it_be(:author) { create(:user) }

  def draft(**attributes)
    Announcement.create!(event:, author:, title: "December Update", content: { type: "doc", content: [] }, **attributes)
  end

  def publications
    PublicActivity::Activity.where(key: "announcement.published")
  end

  describe "logging publication" do
    around { |example| PublicActivity.with_tracking { example.run } }

    it "logs one ownerless activity for the organization when published outside a request" do
      announcement = draft

      announcement.mark_published!

      expect(publications.sole).to have_attributes(trackable: announcement, owner: nil, recipient: nil, event_id: event.id)
    end

    it "doesn't log drafts, edits or deletions" do
      announcement = draft
      draft(aasm_state: :template_draft).mark_draft!

      announcement.update!(title: "January Update")
      announcement.destroy!

      expect(PublicActivity::Activity.where(trackable_type: "Announcement")).to be_empty
    end

    it "doesn't log a publish that fails validation" do
      announcement = draft(title: "")

      expect(announcement.mark_published!).to be(false)

      expect(announcement.reload).to be_draft
      expect(publications).to be_empty
    end

    it "keeps the activity in the feed once the announcement is deleted" do
      announcement = draft
      announcement.mark_published!

      announcement.destroy!

      expect(publications.sole).to have_attributes(trackable: nil, trackable_is_deletable?: true)
    end
  end
end
