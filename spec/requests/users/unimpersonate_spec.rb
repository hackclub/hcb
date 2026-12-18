# frozen_string_literal: true

require "rails_helper"

RSpec.describe "POST /users/:id/unimpersonate", type: :request do
  it "is reachable when the impersonation session mirrors an unverified target" do
    admin = create(:user, :make_admin)
    shadow = create(:user, verified: false, creation_method: :first_robotics_form)

    impersonation_session = create(
      :user_session,
      user: shadow,
      verified: false,
      impersonated_by: admin,
      expiration_at: 1.hour.from_now,
    )

    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(impersonation_session)

    post "/users/#{shadow.id}/unimpersonate"

    expect(response.location.to_s).not_to include("/users/auth"),
                                          "Expected /users/<id>/unimpersonate to reach the action and redirect " \
                                          "to root_path. Got #{response.status} #{response.location.inspect}, " \
                                          "which means `signed_in_user` is still gating the unverified-target " \
                                          "impersonation session and the admin is locked out."
    expect(response).to redirect_to(root_path)
  end

  # The admin's fresh session used to be logged as "logged into HCB", as if
  # they had signed in again.
  it "records that the admin stopped impersonating, not a login" do
    freeze_time do
      admin = create(:user, :make_admin, full_name: "Orpheus the Dinosaur")
      user = create(:user, full_name: "Hack Clubber")

      impersonation_session = create(
        :user_session,
        user:,
        verified: true,
        impersonated_by: admin,
        expiration_at: 1.hour.from_now,
      )

      allow_any_instance_of(SessionsHelper)
        .to receive(:find_current_session)
        .and_return(impersonation_session)

      PublicActivity.with_tracking do
        post "/users/#{user.id}/unimpersonate"
      end

      expect(response).to redirect_to(root_path)

      activity = PublicActivity::Activity.sole
      expect(activity.key).to eq("user_session.unimpersonate")
      expect(activity.trackable).to eq(impersonation_session)
      expect(activity.owner).to eq(admin)
      expect(activity.recipient).to eq(admin)

      admin_html = activity.render(ApplicationController.renderer, current_user: admin)
      expect(rendered_text(admin_html)).to eq("You stopped impersonating Hack Clubber on HCB less than a minute ago")

      link = Nokogiri::HTML5.fragment(admin_html).at_css("a[href='#{Rails.application.routes.url_helpers.admin_user_path(user)}']")
      expect(link.text).to eq("Hack Clubber")

      # Activity#render memoizes its params on the instance, so fetch it again.
      user_html = PublicActivity::Activity.sole.render(ApplicationController.renderer, current_user: user)
      expect(rendered_text(user_html)).to eq("")
    end
  end

  def rendered_text(raw_html)
    Nokogiri::HTML5
      .fragment(raw_html)
      .text
      .squish
  end
end
