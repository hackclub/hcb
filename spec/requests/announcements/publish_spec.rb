# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Publishing an announcement", type: :request do
  let_it_be(:event) { create(:event) }
  let_it_be(:author) { create(:user) }
  let_it_be(:manager) { create(:user) }
  let(:content) { { type: "doc", content: [] } }
  let(:announcement) { Announcement.create!(event:, author:, title: "December Update", content:) }

  before_all do
    create(:organizer_position, user: author, event:, role: :manager)
    create(:organizer_position, user: manager, event:, role: :manager)
    # AnnouncementsController#update compares the author to the system user.
    create(:user, id: User::SYSTEM_USER_ID, email: User::SYSTEM_USER_EMAIL)
  end

  around { |example| PublicActivity.with_tracking { example.run } }

  def sign_in_with(user)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(create(:user_session, user:))
  end

  def publications
    PublicActivity::Activity.where(key: "announcement.published")
  end

  it "credits the manager who published it, not the author" do
    sign_in_with manager

    post publish_announcement_path(announcement)

    expect(publications.sole).to have_attributes(trackable: announcement, owner: manager, recipient: nil, event_id: event.id)
  end

  it "logs a draft published from the editor" do
    sign_in_with author

    patch announcement_path(announcement), params: { announcement: { title: "December Update", json_content: content.to_json, draft: "false" } }

    expect(publications.sole).to have_attributes(trackable: announcement, owner: author, event_id: event.id)
  end

  # Opening the "New announcement" page saves a blank draft, and the editor
  # autosaves it.
  it "logs nothing for drafts" do
    sign_in_with author

    get event_announcements_new_path(event)
    patch announcement_path(announcement), params: { announcement: { title: "Still a draft", json_content: content.to_json, autosave: "true" } }
    patch announcement_path(announcement), params: { announcement: { title: "Still a draft", json_content: content.to_json, draft: "true" } }

    expect(Announcement.where(event:).map(&:aasm_state)).to eq(%w[draft draft])
    expect(PublicActivity::Activity.where(trackable_type: "Announcement")).to be_empty
  end

  it "logs nothing when the announcement can't be published" do
    sign_in_with author
    announcement.update!(title: "")

    post publish_announcement_path(announcement)

    expect(announcement.reload).to be_draft
    expect(publications).to be_empty
  end

  it "logs nothing when the announcement is deleted" do
    sign_in_with manager

    delete announcement_path(announcement)

    expect(Announcement.find_by(id: announcement.id)).to be_nil
    expect(PublicActivity::Activity.where(trackable_type: "Announcement")).to be_empty
  end

  it "notifies the organization's Discord channel" do
    event.update!(discord_guild_id: "222222222222222222", discord_channel_id: "333333333333333333")
    sign_in_with manager

    post publish_announcement_path(announcement)

    expect(Discord::ProcessNotificationJob).to have_been_enqueued.with(publications.sole.id)
  end
end
