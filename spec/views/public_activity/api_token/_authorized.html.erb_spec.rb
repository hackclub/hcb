# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/api_token/_authorized" do
  let(:user) { create(:user, full_name: "Jane Doe") }
  let(:admin) { create(:user, :make_admin, full_name: "Admin Person") }
  let(:token) { create(:api_token, user:) }

  def activity(owner: user, **parameters)
    PublicActivity::Activity.create!(trackable: token, key: "api_token.authorized", owner:, recipient: user, parameters: parameters.stringify_keys)
  end

  def render_for(activity, viewer)
    render partial: "public_activity/api_token/authorized", locals: { activity: activity.reload, p: {}, current_user: viewer }
    Nokogiri::HTML(rendered)
  end

  it "describes the authorization to the user, with scopes and a link to their security page" do
    html = render_for(activity(application_name: "HCB Mobile", scopes: ["read", "write"]), user)

    expect(html.text.squish).to include("You authorized HCB Mobile to access your account (read, write)")
    expect(html.css("a").map { |a| a["href"] }).to include(settings_security_path)
  end

  it "describes the authorization to an admin and links to the user's security page" do
    html = render_for(activity(application_name: "HCB Mobile", scopes: ["read"]), admin)

    expect(html.text.squish).to include("Jane Doe authorized HCB Mobile to access their account (read)")
    expect(html.css("a").map { |a| a["href"] }).to include(security_user_path(user))
  end

  it "never shows the token" do
    text = render_for(activity(application_name: "HCB Mobile", scopes: ["read"]), user).text

    expect(text).not_to include(token.token)
    expect(text).not_to include(token.abbreviated)
  end

  it "still renders after the app is deleted" do
    token.update!(application: nil)

    expect(render_for(activity(application_name: "Acme Bot", scopes: []), user).text.squish)
      .to include("You authorized Acme Bot to access your account")
  end
end
