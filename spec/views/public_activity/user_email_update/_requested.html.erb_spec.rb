# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/user_email_update/_requested" do
  let(:user) { create(:user, full_name: "Jane Doe", email: "jane@old.example") }
  let(:admin) { create(:user, :make_admin, full_name: "Admin Person") }
  let(:email_update) { User::EmailUpdate.create!(user:, original: user.email, replacement: "jane@new.example", updated_by: user) }
  let(:activity) do
    PublicActivity::Activity.create!(
      trackable: email_update, key: "user_email_update.requested", owner: user, recipient: user,
      parameters: { "original" => "jane@old.example", "replacement" => "jane@new.example" }
    )
  end

  def render_for(viewer)
    render partial: "public_activity/user_email_update/requested", locals: { activity: activity.reload, p: {}, current_user: viewer }
    Nokogiri::HTML(rendered)
  end

  it "shows the user the full address they asked to change to, linking to their security settings" do
    html = render_for(user)

    expect(html.text.squish).to include("You requested to change your email to jane@new.example")
    expect(html.css("a").map { |a| a["href"] }).to include(settings_security_path)
  end

  it "shows an admin only the new address's domain, linking to the user's security page" do
    html = render_for(admin)

    expect(html.text.squish).to include("Jane Doe requested to change their email to …@new.example")
    expect(html.text).not_to include("jane@new.example")
    expect(html.css("a").map { |a| a["href"] }).to include(security_user_path(user))
  end
end
