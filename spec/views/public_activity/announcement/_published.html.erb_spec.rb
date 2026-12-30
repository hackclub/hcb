# frozen_string_literal: true

require "rails_helper"

# Rendered the way Turbo broadcasts do: outside a request, with the viewer
# passed as a local.
RSpec.describe "public_activity/announcement/_published" do
  let_it_be(:event) { create(:event, name: "Hack Club HQ") }
  let_it_be(:publisher) { create(:user, full_name: "Orpheus Dino") }
  let(:template_type) { nil }
  let(:announcement) { Announcement.create!(event:, author: create(:user), title: "December Update", content: { type: "doc", content: [] }, aasm_state: :published, template_type:) }
  let(:owner) { publisher }
  let(:activity) { PublicActivity::Activity.create!(trackable: announcement, key: "announcement.published", owner:, event_id: event.id) }

  def page_for(viewer)
    Nokogiri::HTML(ApplicationController.render(partial: "public_activity/activity", formats: [:html], locals: { activity: activity.reload, current_user: viewer }))
  end

  it "says who published which announcement, and links it" do
    page = page_for(create(:user, :make_auditor))

    expect(page.text.squish).to start_with("Orpheus Dino published the announcement December Update on Hack Club HQ")
    expect(page.css("a").map { |a| a["href"] }).to eq([announcement_path(announcement), "/#{event.slug}", announcement_path(announcement)])
  end

  it "addresses the publisher as you" do
    create(:organizer_position, user: publisher, event:)

    expect(page_for(publisher).text.squish).to start_with("You published the announcement December Update on Hack Club HQ")
  end

  context "when the monthly job published it" do
    let(:owner) { nil }
    let(:template_type) { Announcement::Templates::Monthly.name }

    it "credits HCB instead of an unnamed user" do
      text = page_for(create(:user, :make_auditor)).text.squish

      expect(text).to start_with("HCB published the monthly announcement December Update on Hack Club HQ")
      expect(text).not_to include("A user")
    end
  end

  context "once the announcement is deleted" do
    before do
      activity
      announcement.destroy!
    end

    it "still renders, without its title or a link" do
      page = page_for(create(:user, :make_auditor))

      expect(page.text.squish).to start_with("Orpheus Dino published a deleted announcement")
      expect(page.text).not_to include("December Update")
      expect(page.css("a")).to be_empty
    end
  end
end
