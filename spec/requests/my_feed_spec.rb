# frozen_string_literal: true

require "rails_helper"

RSpec.describe "GET /my/feed", type: :request do
  let(:user) { create(:user) }

  before { authz_sign_in(user) }

  def follow_with_announcement(event, title)
    user.event_follows.create!(event:)
    Announcement.create!(event:, author: create(:user), title:, content: { type: "doc", content: [] }, aasm_state: :published, published_at: Time.current)
  end

  it "shows announcements of followed transparent and private orgs, but not of a demo org", :aggregate_failures do
    follow_with_announcement(create(:event, is_public: true), "Transparent news")
    follow_with_announcement(create(:event, is_public: false), "Private news")
    follow_with_announcement(create(:event, :demo_mode, is_public: true), "Demo news")

    get my_feed_path

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Transparent news", "Private news")
    expect(response.body).not_to include("Demo news")
  end

  it "shows a demo org's announcements to its own team" do
    follow_with_announcement(create(:event, :demo_mode, organizers: [user]), "Demo news")

    get my_feed_path

    expect(response.body).to include("Demo news")
  end
end
