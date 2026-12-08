# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Users::EmailUpdatesController", type: :request do
  let(:user) { create(:user, email: "old@example.com") }
  let(:user_session) { create(:user_session, user:) }

  before do
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(user_session)
  end

  describe "GET /email_updates/authorize" do
    it "redirects with an error for an unknown authorization token" do
      get authorize_email_updates_path(authorization_token: "does-not-exist")

      expect(response).to redirect_to(root_path)
      expect(flash[:error]).to eq("This authorization token has expired, please request another.")
    end
  end

  describe "GET /email_updates/verify" do
    it "redirects with an error for an unknown verification token" do
      get verify_email_updates_path(verification_token: "does-not-exist")

      expect(response).to redirect_to(root_path)
      expect(flash[:error]).to eq("This authorization token has expired, please request another.")
    end
  end

  describe "activity feed" do
    around do |example|
      PublicActivity.with_tracking { example.run }
    end

    def request_change(replacement: "new@example.org")
      User::EmailUpdate.create!(user:, original: user.email, replacement:, updated_by: user)
    end

    def activities(key)
      PublicActivity::Activity.where(key:)
    end

    it "logs a request for the user when they ask to change their email" do
      email_update = request_change

      activity = activities("user_email_update.requested").sole
      expect(activity.trackable).to eq(email_update)
      expect(activity.owner).to eq(user)
      expect(activity.recipient).to eq(user)
      expect(activity.event_id).to be_nil
      expect(activity.parameters).to eq("original" => "old@example.com", "replacement" => "new@example.org")
      expect(activities("user_email_update.confirmed")).to be_empty
    end

    it "logs nothing more after only one of the two links is clicked" do
      email_update = request_change

      get verify_email_updates_path(verification_token: email_update.verification_token)

      expect(user.reload.email).to eq("old@example.com")
      expect(activities("user_email_update.confirmed")).to be_empty
      expect(activities("user_email_update.requested").count).to eq(1)
    end

    it "logs exactly one confirmation once both links are clicked (verify, then authorize)" do
      email_update = request_change

      get verify_email_updates_path(verification_token: email_update.verification_token)
      get authorize_email_updates_path(authorization_token: email_update.authorization_token)

      expect(user.reload.email).to eq("new@example.org")
      activity = activities("user_email_update.confirmed").sole
      expect(activity.trackable).to eq(email_update)
      expect(activity.owner).to eq(user)
      expect(activity.recipient).to eq(user)
      expect(activity.event_id).to be_nil
      expect(activity.parameters).to eq("original" => "old@example.com", "replacement" => "new@example.org")
    end

    it "logs exactly one confirmation once both links are clicked (authorize, then verify)" do
      email_update = request_change

      get authorize_email_updates_path(authorization_token: email_update.authorization_token)
      get verify_email_updates_path(verification_token: email_update.verification_token)

      expect(user.reload.email).to eq("new@example.org")
      expect(activities("user_email_update.confirmed").count).to eq(1)
    end

    it "doesn't log a second confirmation when a link is clicked again" do
      email_update = request_change

      get verify_email_updates_path(verification_token: email_update.verification_token)
      get authorize_email_updates_path(authorization_token: email_update.authorization_token)
      get authorize_email_updates_path(authorization_token: email_update.authorization_token)

      expect(activities("user_email_update.confirmed").count).to eq(1)
    end

    it "logs nothing for a request made stale by a newer one" do
      stale = request_change(replacement: "first@example.org")
      request_change(replacement: "second@example.org")

      expect(stale.reload).to be_stale
      get verify_email_updates_path(verification_token: stale.verification_token)
      get authorize_email_updates_path(authorization_token: stale.authorization_token)

      expect(user.reload.email).to eq("old@example.com")
      expect(activities("user_email_update.confirmed")).to be_empty
      expect(activities("user_email_update.requested").map { |a| a.parameters["replacement"] })
        .to contain_exactly("first@example.org", "second@example.org")
    end

    it "logs nothing for an expired request" do
      email_update = request_change

      travel_to (User::EmailUpdate::EXPIRATION + 1.minute).from_now do
        get verify_email_updates_path(verification_token: email_update.verification_token)
        get authorize_email_updates_path(authorization_token: email_update.authorization_token)
      end

      expect(flash[:error]).to eq("This authorization token has expired, please request another.")
      expect(user.reload.email).to eq("old@example.com")
      expect(activities("user_email_update.confirmed")).to be_empty
    end

    it "logs only a confirmation, owned by the admin, when an admin changes someone's email" do
      admin = create(:user, :make_admin)

      email_update = User::EmailUpdate.create!(user:, original: user.email, replacement: "new@example.org", updated_by: admin)

      expect(user.reload.email).to eq("new@example.org")
      expect(activities("user_email_update.requested")).to be_empty
      activity = activities("user_email_update.confirmed").sole
      expect(activity.trackable).to eq(email_update)
      expect(activity.owner).to eq(admin)
      expect(activity.recipient).to eq(user)
    end

    it "logs a request, not a confirmation, when an admin changes their own email" do
      admin = create(:user, :make_admin, email: "admin@example.com")

      User::EmailUpdate.create!(user: admin, original: admin.email, replacement: "admin@example.org", updated_by: admin)

      expect(admin.reload.email).to eq("admin@example.com")
      expect(activities("user_email_update.requested").sole.owner).to eq(admin)
      expect(activities("user_email_update.confirmed")).to be_empty
    end

    it "shows the activities in the user's feed but in no organization's audit log" do
      event = create(:event)
      create(:organizer_position, user:, event:)
      email_update = request_change
      get verify_email_updates_path(verification_token: email_update.verification_token)
      get authorize_email_updates_path(authorization_token: email_update.authorization_token)

      logged = activities(%w[user_email_update.requested user_email_update.confirmed])
      expect(logged.count).to eq(2)
      expect(PublicActivity::Activity.for_user(user)).to include(*logged)
      expect(PublicActivity::Activity.for_event(event)).not_to include(*logged)
      expect(PublicActivity::Activity.for_user(create(:user))).not_to include(*logged)
    end

    it "still emails an authorization link to the old address" do
      expect { request_change }.to change { ActionMailer::Base.deliveries.count }.by(2)

      expect(ActionMailer::Base.deliveries.last(2).flat_map(&:to)).to contain_exactly("old@example.com", "new@example.org")
    end
  end
end
