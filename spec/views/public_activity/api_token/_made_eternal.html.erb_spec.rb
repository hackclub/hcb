# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/api_token/_made_eternal" do
  let_it_be(:user) { create(:user, full_name: "Jane Doe") }
  let_it_be(:admin) { create(:user, :make_admin, full_name: "Admin Person") }
  let_it_be(:token) { create(:api_token, user:) }

  def activity(owner: user, **parameters)
    PublicActivity::Activity.create!(trackable: token, key: "api_token.made_eternal", owner:, recipient: user, parameters: parameters.stringify_keys)
  end

  def render_for(activity, viewer)
    render partial: "public_activity/api_token/made_eternal", locals: { activity: activity.reload, p: {}, current_user: viewer }
    Nokogiri::HTML(rendered)
  end

  it "tells the user an admin made the access permanent" do
    html = render_for(activity(owner: admin, application_name: "HCB Mobile"), user)

    expect(html.text.squish).to include("Admin Person made HCB Mobile's access to your account permanent")
    expect(html.css("a").map { |a| a["href"] }).to include(settings_security_path)
  end

  it "names the user to the admin who did it" do
    html = render_for(activity(owner: admin, application_name: "HCB Mobile"), admin)

    expect(html.text.squish).to include("You made HCB Mobile's access to Jane Doe's account permanent")
    expect(html.css("a").map { |a| a["href"] }).to include(security_user_path(user))
  end
end
