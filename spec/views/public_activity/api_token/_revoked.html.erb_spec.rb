# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/api_token/_revoked" do
  let_it_be(:user) { create(:user, full_name: "Jane Doe") }
  let_it_be(:admin) { create(:user, :make_admin, full_name: "Admin Person") }
  let_it_be(:token) { create(:api_token, user:) }

  def activity(owner: user, **parameters)
    PublicActivity::Activity.create!(trackable: token, key: "api_token.revoked", owner:, recipient: user, parameters: parameters.stringify_keys)
  end

  def render_for(activity, viewer)
    render partial: "public_activity/api_token/revoked", locals: { activity: activity.reload, p: {}, current_user: viewer }
    Nokogiri::HTML(rendered)
  end

  it "describes the revocation to the user" do
    html = render_for(activity(application_name: "Acme Bot"), user)

    expect(html.text.squish).to include("You revoked Acme Bot's access")
    expect(html.css("a").map { |a| a["href"] }).to include(settings_security_path)
  end

  it "names the user to an admin" do
    html = render_for(activity(application_name: "Acme Bot"), admin)

    expect(html.text.squish).to include("Jane Doe revoked Acme Bot's access")
    expect(html.css("a").map { |a| a["href"] }).to include(security_user_path(user))
  end
end
