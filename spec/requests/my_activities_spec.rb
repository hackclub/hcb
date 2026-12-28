# frozen_string_literal: true

require "rails_helper"

RSpec.describe "My activities", type: :request do
  def sign_in_with(user)
    session = create(:user_session, user:, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(session)
  end

  # The nav toggle swaps only the activities-1 frame, so the stream subscription
  # must live inside it for the toggle to reconnect to the right stream.
  def stream_inside_frame(page: 1)
    frame = Nokogiri::HTML(response.body).at_css("turbo-frame#activities-#{page}")
    expect(frame).to be_present
    frame.at_css("turbo-cable-stream-source")&.[]("signed-stream-name")
  end

  def signed_name(*streamables)
    Turbo::StreamsChannel.signed_stream_name(streamables)
  end

  describe "GET /my/activities" do
    it "subscribes a user to their own activities stream inside the first frame" do
      user = create(:user)
      sign_in_with(user)

      get my_activities_path

      expect(response).to have_http_status(:ok)
      expect(stream_inside_frame).to eq(signed_name(user, "activities"))
    end

    it "renders the first activities frame only once for a non-staff user" do
      user = create(:user)
      sign_in_with(user)

      get my_activities_path

      expect(Nokogiri::HTML(response.body).css("turbo-frame#activities-1").size).to eq(1)
    end

    it "keeps the sidebar feed on other pages that use the user nav" do
      user = create(:user)
      sign_in_with(user)

      get root_path

      expect(Nokogiri::HTML(response.body).css("aside#sidebar turbo-frame#activities-1").size).to eq(1)
    end

    it "subscribes an admin viewing everyone to the admin activities stream" do
      admin = create(:user, :make_admin)
      sign_in_with(admin)
      cookies[:admin_activities] = "everyone"

      get my_activities_path

      expect(stream_inside_frame).to eq(signed_name(admin, "admin_activities"))
    end

    it "subscribes an admin viewing themselves to their own activities stream" do
      admin = create(:user, :make_admin)
      sign_in_with(admin)
      cookies[:admin_activities] = "myself"

      get my_activities_path

      expect(stream_inside_frame).to eq(signed_name(admin, "activities"))
    end

    it "subscribes an auditor viewing everyone to the admin activities stream" do
      auditor = create(:user, :make_auditor)
      sign_in_with(auditor)
      cookies[:admin_activities] = "everyone"

      get my_activities_path

      expect(stream_inside_frame).to eq(signed_name(auditor, "admin_activities"))
    end

    it "subscribes an admin pretending not to be one to their own activities stream" do
      admin = create(:user, :make_admin, pretend_is_not_admin: true)
      sign_in_with(admin)
      cookies[:admin_activities] = "everyone"

      get my_activities_path

      expect(stream_inside_frame).to eq(signed_name(admin, "activities"))
    end

    it "ignores the admin activities cookie for non-admins" do
      user = create(:user)
      sign_in_with(user)
      cookies[:admin_activities] = "everyone"

      get my_activities_path

      expect(stream_inside_frame).to eq(signed_name(user, "activities"))
    end

    describe "with scope=everyone (the admin homepage's See all)" do
      it "shows an auditor everyone's activity without changing their saved feed" do
        auditor = create(:user, :make_auditor)
        sign_in_with(auditor)
        cookies[:admin_activities] = "myself"
        create_list(:user, 26).each { |user| PublicActivity::Activity.create!(trackable: user, key: "user.create") }

        get my_activities_path(scope: "everyone")

        expect(stream_inside_frame).to eq(signed_name(auditor, "admin_activities"))
        expect(response.cookies).not_to have_key("admin_activities")
        next_page = Nokogiri::HTML(response.body).at_css("turbo-frame#activities-2")
        expect(next_page["src"]).to include("page=2").and end_with("&scope=everyone")
      end

      it "is ignored for non-admins" do
        user = create(:user)
        sign_in_with(user)

        get my_activities_path(scope: "everyone")

        expect(stream_inside_frame).to eq(signed_name(user, "activities"))
      end
    end

    it "only subscribes from the first page so lazy-loaded pages don't double up" do
      user = create(:user)
      sign_in_with(user)

      get my_activities_path(page: 2)

      expect(response).to have_http_status(:ok)
      expect(stream_inside_frame(page: 2)).to be_nil
    end
  end
end
