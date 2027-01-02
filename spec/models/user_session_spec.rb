# frozen_string_literal: true

require "rails_helper"

RSpec.describe User::Session, type: :model do
  it "is valid" do
    user_session = create(:user_session)
    expect(user_session).to be_valid
  end

  it "can be searched by session_token" do
    token = SecureRandom.urlsafe_base64
    user_session = create(:user_session, session_token: token)
    expect(User::Session.find_by(session_token: token)).to eq(user_session)
  end

  context "when user is locked" do
    it "can't be created" do
      user = create(:user, locked_at: Time.now)
      expect { create(:user_session, verified: true, user:) }.to raise_error(ActiveRecord::RecordInvalid)
    end

    it "can be created when impersonated" do
      user = create(:user, locked_at: Time.now)
      admin_user = create(:user, access_level: :admin)
      user_session = create(:user_session, verified: true, user:, impersonated_by: admin_user)
      expect(user_session).to be_valid
    end
  end

  describe "#sudo_mode?" do
    it "returns true unless the user has the feature flag enabled" do
      user_session = create(:user_session)

      expect(user_session).to be_sudo_mode
    end

    it "returns false if there are no associated logins" do
      user_session = create(:user_session, verified: true)
      Flipper.enable(:sudo_mode_2015_07_21, user_session.user)

      expect(user_session).not_to be_sudo_mode
    end

    it "measures the sudo window from login completion rather than creation" do
      freeze_time do
        user = create(:user)
        Flipper.enable(:sudo_mode_2015_07_21, user)
        user_session = create(:user_session, verified: true, user:)
        _initial_login = create(
          :login,
          user:,
          user_session:,
          aasm_state: "complete",
          authenticated_with_email: true,
          created_at: 3.hours.ago,
          completed_at: 2.hours.ago - 1.second,
        )

        expect(user_session).not_to be_sudo_mode

        _reauth_login = create(
          :login,
          is_reauthentication: true,
          user:,
          user_session:,
          aasm_state: "complete",
          authenticated_with_email: true,
          created_at: 2.hours.ago - 10.minutes,
          completed_at: 2.hours.ago,
        )

        expect(user_session).to be_sudo_mode
      end
    end

    it "falls back to created_at for legacy completed logins without completed_at" do
      freeze_time do
        user = create(:user)
        Flipper.enable(:sudo_mode_2015_07_21, user)
        user_session = create(:user_session, verified: true, user:)
        _initial_login = create(
          :login,
          user:,
          user_session:,
          aasm_state: "complete",
          authenticated_with_email: true,
          created_at: 2.hours.ago - 1.second,
          completed_at: nil,
        )

        expect(user_session).not_to be_sudo_mode

        _login = create(
          :login,
          is_reauthentication: true,
          user:,
          user_session:,
          aasm_state: "complete",
          authenticated_with_email: true,
          created_at: 2.hours.ago,
          completed_at: nil,
        )

        expect(user_session).to be_sudo_mode
      end
    end
  end

  describe "#last_reauthenticated_at" do
    it "returns nil if there was only an initial login" do
      user_session = create(:user_session, verified: true)
      initial_login = create(:login, user: user_session.user, authenticated_with_email: true)
      initial_login.update!(user_session:)

      expect(user_session.last_reauthenticated_at).to be_nil
    end

    it "returns the latest reauthentication completion time" do
      user_session = create(:user_session, verified: true)
      initial_login = create(:login, user: user_session.user, authenticated_with_email: true)
      initial_login.update!(user_session:)

      travel(1.hour)
      reauth1 = create(:login, user: user_session.user, authenticated_with_email: true, is_reauthentication: true)
      reauth1.update!(user_session:)

      travel(1.hour)
      reauth2 = create(:login, user: user_session.user, is_reauthentication: true)
      travel(10.minutes)
      reauth2.update!(authenticated_with_email: true)
      reauth2.update!(user_session:)

      expect(user_session.last_reauthenticated_at).to eq(reauth2.reload.completed_at)
      expect(user_session.last_reauthenticated_at).to be > reauth2.created_at
    end

    it "falls back to created_at when completed_at is nil" do
      freeze_time do
        user_session = create(:user_session, verified: true)
        reauth = create(
          :login,
          user: user_session.user,
          user_session:,
          aasm_state: "complete",
          authenticated_with_email: true,
          is_reauthentication: true,
          created_at: 1.hour.ago,
          completed_at: nil,
        )

        expect(user_session.last_reauthenticated_at).to eq(reauth.created_at)
      end
    end
  end

  describe "public activity" do
    # The rendered copy ends in a relative timestamp, so the clock is frozen:
    # "less than a minute ago" turns into "1 minute ago" if a slow CI runner
    # takes 30 seconds between creating the session and rendering it.
    specify "new sessions are tracked in public activity" do
      freeze_time do
        user = create(:user, full_name: "Hack Clubber")

        PublicActivity.with_tracking do
          create(:user_session, verified: true, user:)
        end

        activity = PublicActivity::Activity.sole
        rendered = rendered_text(activity.render(ApplicationController.renderer, current_user: user))
        expect(rendered).to eq("You logged into HCB less than a minute ago")
      end
    end

    specify "impersonated sessions are only rendered to admins" do
      freeze_time do
        admin = create(:user, :make_admin, full_name: "Orpheus the Dinosaur")
        user = create(:user, full_name: "Hack Clubber")

        PublicActivity.with_tracking do
          create(:user_session, verified: true, user:, impersonated_by: admin)
        end

        activity = PublicActivity::Activity.sole
        user_rendered = rendered_text(activity.render(ApplicationController.renderer, current_user: user))
        expect(user_rendered).to eq("")

        activity = PublicActivity::Activity.sole
        admin_html = activity.render(ApplicationController.renderer, current_user: admin)
        expect(rendered_text(admin_html)).to eq("You impersonated Hack Clubber on HCB less than a minute ago")

        link = Nokogiri::HTML5.fragment(admin_html).at_css("a[href='#{Rails.application.routes.url_helpers.admin_user_path(user)}']")
        expect(link.text).to eq("Hack Clubber")
      end
    end

    def rendered_text(raw_html)
      Nokogiri::HTML5
        .fragment(raw_html)
        .text
        .squish
    end

    specify "attributes unverified session creation to the underlying user in the audit feed" do
      user = create(:user, verified: false, full_name: "Unverified User")

      PublicActivity.with_tracking do
        User::Session.create!(
          user:,
          verified: false,
          session_token: SecureRandom.urlsafe_base64,
          expiration_at: 1.week.from_now,
        )
      end

      activity = PublicActivity::Activity.sole
      expect(activity.owner_id).to eq(user.id)
      expect(activity.owner_type).to eq("User")
    end

    specify "does not create an activity for a session with no associated user" do
      PublicActivity.with_tracking do
        User::Session.create!(
          user: nil,
          verified: false,
          session_token: SecureRandom.urlsafe_base64,
          expiration_at: 1.week.from_now,
        )
      end

      expect(PublicActivity::Activity.count).to eq(0)
    end

    specify "creates an activity when a user is later assigned to a previously anonymous session" do
      user = create(:user, full_name: "Hack Clubber")

      session = PublicActivity.with_tracking do
        User::Session.create!(
          user: nil,
          verified: false,
          session_token: SecureRandom.urlsafe_base64,
          expiration_at: 1.week.from_now,
        )
      end

      expect(PublicActivity::Activity.count).to eq(0)

      PublicActivity.with_tracking do
        session.update!(user:, verified: true)
      end

      activity = PublicActivity::Activity.sole
      expect(activity.owner_id).to eq(user.id)
      expect(activity.owner_type).to eq("User")
    end
  end

  describe "verified/unverified mismatch validation" do
    it "rejects a verified session for an unverified user" do
      unverified_user = create(:user, verified: false)

      session = build(
        :user_session,
        user: unverified_user,
        verified: true,
      )

      expect(session).not_to be_valid
      expect { session.errors.full_messages }.not_to raise_error
      expect(session.errors.full_messages.join(" ")).to match(/verified/i)
    end

    it "rejects an unverified session for a verified user" do
      verified_user = create(:user, verified: true)

      session = build(
        :user_session,
        user: verified_user,
        verified: false,
      )

      expect(session).not_to be_valid
      expect { session.errors.full_messages }.not_to raise_error
    end
  end

  describe "#update_session_timestamps" do
    [true, false].each do |with_user|
      it "gives #{with_user ? 'unverified' : 'anonymous'} sessions an hourly grace period capped at one day" do
        freeze_time do
          user = create(:user, verified: false, session_validity_preference: 2.weeks.to_i) if with_user
          session = create(:user_session, user:, verified: false, created_at: 7.days.ago, expiration_at: 30.minutes.from_now)

          session.update_session_timestamps
          expect(session.reload.expiration_at).to eq(1.hour.from_now)

          24.times do
            travel(59.minutes)
            session.update_session_timestamps
          end
          expect(session.reload.expiration_at).to eq(session.created_at + 8.days)
        end
      end
    end

    it "does not renew impersonated sessions" do
      freeze_time do
        user = create(:user)
        session = create(:user_session, user:, impersonated_by: create(:user), expiration_at: 30.minutes.from_now)

        session.update_session_timestamps

        expect(session.reload.expiration_at).to eq(30.minutes.from_now)
      end
    end

    it "honors the underlying user's session_validity_preference even when the session is unverified" do
      preference_seconds = SessionsHelper::SESSION_DURATION_OPTIONS.fetch("15 minutes")
      user = create(
        :user,
        verified: false,
        session_validity_preference: preference_seconds,
      )
      session = create(
        :user_session,
        user:,
        verified: false,
        last_seen_at: 1.hour.ago,
        expiration_at: 3.weeks.from_now,
      )

      session.update_session_timestamps

      session.reload
      expected_max = preference_seconds.seconds.from_now + 1.minute # generous slack
      expect(session.expiration_at).to be <= expected_max
    end
  end

  describe "versioning" do
    it "leaves no copy of the user agent in the session's versions", versioning: true do
      session = create(:user_session, user_agent: "fake firefox")

      session.update!(user_agent: nil)

      versions = PaperTrail::Version.where(item_type: "User::Session", item_id: session.id)
      expect(versions.map(&:object).compact.join).not_to include("fake firefox")
    end
  end
end
