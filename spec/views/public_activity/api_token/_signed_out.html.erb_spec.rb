# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/api_token/_signed_out" do
  let_it_be(:user) { create(:user, full_name: "Jane Doe") }
  let_it_be(:admin) { create(:user, :make_admin, full_name: "Admin Person") }
  let_it_be(:token) { create(:api_token, user:) }

  def activity(owner: user, **parameters)
    PublicActivity::Activity.create!(trackable: token, key: "api_token.signed_out", owner:, recipient: user, parameters: parameters.stringify_keys)
  end

  def render_for(activity, viewer)
    render partial: "public_activity/api_token/signed_out", locals: { activity: activity.reload, p: {}, current_user: viewer }
    Nokogiri::HTML(rendered)
  end

  it "describes the sign-out to the user" do
    expect(render_for(activity(application_name: "HCB Mobile"), user).text.squish).to include("You signed out of HCB Mobile")
  end

  it "names the user to an admin" do
    expect(render_for(activity(application_name: "HCB Mobile"), admin).text.squish).to include("Jane Doe signed out of HCB Mobile")
  end
end
