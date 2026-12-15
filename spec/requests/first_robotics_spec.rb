# frozen_string_literal: true

require "rails_helper"

RSpec.describe "FIRST Robotics landing page", type: :request do
  it "redirects the short URL permanently and keeps referral and campaign parameters" do
    get "/for/first", params: { ref: "team", utm_source: "flyer" }

    expect(response).to have_http_status(:moved_permanently)
    expect(response).to redirect_to("/for/first-robotics?ref=team&utm_source=flyer")
  end

  it "lets visitors find the page and apply for their team without signing in first" do
    get "/for/first-robotics", params: { ref: "team" }

    expect(response).to have_http_status(:ok)
    expect(response.headers["X-Robots-Tag"]).to be_blank
    assert_select "link[rel='canonical'][href=?]", first_robotics_url
    assert_select "header a[href=?]", auth_users_path, text: "Log in"
    assert_select "header a[href='#talk-to-us']", count: 1
    assert_select "header a[href^='/for/']", count: 0
    assert_select "footer a[href=?]", first_robotics_path
    assert_select "h1", /FIRST Robotics/
    assert_select ".first-hero p", /FRC, FTC, and FLL/
    assert_select "a[href=?]", apply_path(ref: "team"), text: "Apply for HCB"
    assert_select "a[href$='.pdf']"
    assert_select "#talk-to-us a[href='mailto:hcb@hackclub.com']"
  end

  it "shows team examples for each FIRST program and links to the directory" do
    get first_robotics_path

    %w[FRC FTC FLL].each do |program|
      assert_select ".mk-first-directory li a", text: /#{program} \d+/
    end
    assert_select "a[href='https://hackclub.com/fiscal-sponsorship/directory/first']"
    assert_select "a[href='https://hcb.hackclub.com/prototypes']"
  end

  it "shows the dashboard link in the compact header when signed in" do
    user = create(:user, verified: true)
    session = create(:user_session, user:, verified: true, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)

    get first_robotics_path

    assert_select "header a[href=?]", root_path, text: /Dashboard/
    assert_select "header a[href=?]", auth_users_path, count: 0
    assert_select "a[href=?]", apply_path, text: "Apply for HCB"
  end
end
