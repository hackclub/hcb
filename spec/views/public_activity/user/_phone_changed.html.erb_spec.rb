# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/user/_phone_changed" do
  let_it_be(:user) { create(:user, full_name: "Jane Doe") }
  let_it_be(:admin) { create(:user, :make_admin, full_name: "Admin Person") }

  def activity(owner: user, **parameters)
    PublicActivity::Activity.create!(trackable: user, key: "user.phone_changed", owner:, recipient: user, parameters: parameters.stringify_keys)
  end

  def render_for(activity, viewer)
    render partial: "public_activity/user/phone_changed", locals: { activity: activity.reload, p: {}, current_user: viewer }
    Nokogiri::HTML(rendered)
  end

  it "describes an added number to the user, masked" do
    html = render_for(activity(change: "added", last_four: "1234"), user)

    expect(html.text.squish).to include("You added ••• 1234 as your phone number")
    expect(html.css("a").map { |a| a["href"] }).to include(settings_security_path)
  end

  it "describes a changed number to the user, masked" do
    expect(render_for(activity(change: "changed", last_four: "1234"), user).text.squish).to include("You changed your phone number to ••• 1234")
  end

  it "describes a removed number without any digits" do
    text = render_for(activity(change: "removed"), user).text.squish

    expect(text).to include("You removed your phone number")
    expect(text).not_to include("•••")
  end

  it "tells the user when an admin changed their number" do
    expect(render_for(activity(owner: admin, change: "changed", last_four: "1234"), user).text.squish)
      .to include("Admin Person changed your phone number to ••• 1234")
  end

  it "names the user to the admin who changed their number and links to their security page" do
    html = render_for(activity(owner: admin, change: "removed"), admin)

    expect(html.text.squish).to include("You removed Jane Doe's phone number")
    expect(html.css("a").map { |a| a["href"] }).to include(security_user_path(user))
  end

  it "describes a user's own change to an admin" do
    expect(render_for(activity(change: "added", last_four: "1234"), admin).text.squish)
      .to include("Jane Doe added ••• 1234 as their phone number")
  end
end
