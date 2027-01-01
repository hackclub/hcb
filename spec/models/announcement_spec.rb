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

  describe "rendering saved content" do
    def save_and_render(*content)
      Nokogiri::HTML5.fragment(draft(content: { type: "doc", content: }).reload.render)
    end

    it "keeps heading levels" do
      headings = [1, 2, 3].map do |level|
        { type: "heading", attrs: { level: }, content: [{ type: "text", text: "Heading #{level}" }] }
      end

      html = save_and_render(*headings)

      expect(html.css("h1, h2, h3").map { |heading| [heading.name, heading.text] }).to eq([["h1", "Heading 1"], ["h2", "Heading 2"], ["h3", "Heading 3"]])
    end

    it "keeps the number a list starts at" do
      item = { type: "listItem", content: [{ type: "paragraph", content: [{ type: "text", text: "Third" }] }] }

      html = save_and_render({ type: "orderedList", attrs: { start: 3 }, content: [item] })

      expect(html.at_css("ol")["start"]).to eq("3")
    end

    it "shows underlined and struck through text" do
      underlined = { type: "text", text: "Under", marks: [{ type: "underline" }] }
      struck = { type: "text", text: "Struck", marks: [{ type: "strike" }] }

      html = save_and_render({ type: "paragraph", content: [underlined, struck] })

      expect(html.css("p > *").map { |mark| [mark.name, mark.text] }).to eq([["u", "Under"], ["s", "Struck"]])
    end
  end
end
