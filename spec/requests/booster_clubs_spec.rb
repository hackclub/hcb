# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Booster clubs landing page", type: :request do
  let(:first_url) { respond_to?(:first_robotics_path) ? first_robotics_path : "https://hackclub.com/fiscal-sponsorship/first" }

  it "lets school clubs find the page, contact HCB, and apply without signing in" do
    get "/for/booster-clubs", params: { ref: "club-fair" }

    expect(response).to have_http_status(:ok)
    expect(response.headers["X-Robots-Tag"]).to be_blank
    assert_select "link[rel='canonical'][href=?]", booster_clubs_url
    assert_select "h1", /booster club/i
    assert_select "header a[href=?]", auth_users_path, text: "Log in"
    assert_select "header a[href='#talk-to-us']", text: "Talk to our team", count: 1
    assert_select "#talk-to-us a[href='mailto:hcb@hackclub.com']"
    assert_select "a[href=?]", apply_path(ref: "club-fair"), text: "Apply for HCB", count: 2
    assert_select "main a[href=?]", "#{first_url}?ref=club-fair", text: "For FIRST Robotics →", count: 1
    assert_select "footer a[href=?]", booster_clubs_path
  end

  it "links to each guide section and shows the trip budget before JavaScript loads" do
    get booster_clubs_path

    %w[budget fundraising spending team].each do |section|
      assert_select "nav a[href=?]", "##{section}"
      assert_select "section##{section}", count: 1
    end
    assert_select "#budget input[readonly]", count: 3
    assert_select "#budget [data-season-budget-target='subtotal']", text: "$930"
    assert_select "#budget [data-season-budget-target='fee']", text: "$70"
    assert_select "#budget output", text: "$1,000"
  end

  it "links signed-in visitors to their dashboard and still lets them apply" do
    user = create(:user, verified: true)
    session = create(:user_session, user:, verified: true, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)

    get booster_clubs_path

    expect(response).to have_http_status(:ok)
    assert_select "header a[href=?]", root_path, text: /Dashboard/
    assert_select "header a[href=?]", auth_users_path, count: 0
    assert_select "a[href=?]", apply_path, text: "Apply for HCB"
    assert_select "main a[href=?]", first_url, text: "For FIRST Robotics →"
  end
end
