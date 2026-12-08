# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/user_email_update/_confirmed" do
  let(:user) { create(:user, full_name: "Jane Doe", email: "jane@old.example") }
  let(:admin) { create(:user, :make_admin, full_name: "Admin Person") }
  let(:other_admin) { create(:user, :make_admin, full_name: "Other Admin") }
  let(:email_update) { User::EmailUpdate.create!(user:, original: user.email, replacement: "jane@new.example", updated_by: user) }

  def activity_by(owner)
    PublicActivity::Activity.create!(
      trackable: email_update, key: "user_email_update.confirmed", owner:, recipient: user,
      parameters: { "original" => "jane@old.example", "replacement" => "jane@new.example" }
    )
  end

  def render_for(activity, viewer)
    render partial: "public_activity/user_email_update/confirmed", locals: { activity: activity.reload, p: {}, current_user: viewer }
    Nokogiri::HTML(rendered).text.squish
  end

  it "shows the user both full addresses when they changed it themself" do
    expect(render_for(activity_by(user), user)).to include("You changed your email from jane@old.example to jane@new.example")
  end

  it "tells the user which admin changed their email" do
    expect(render_for(activity_by(admin), user)).to include("Admin Person changed your email from jane@old.example to jane@new.example")
  end

  it "shows the admin who made the change only the domains" do
    text = render_for(activity_by(admin), admin)

    expect(text).to include("You changed Jane Doe's email from …@old.example to …@new.example")
    expect(text).not_to include("jane@")
  end

  it "shows other admins only the domains" do
    text = render_for(activity_by(user), other_admin)

    expect(text).to include("Jane Doe changed their email from …@old.example to …@new.example")
    expect(text).not_to include("jane@")
  end
end
