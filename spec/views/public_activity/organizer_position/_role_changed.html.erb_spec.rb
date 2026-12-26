# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/organizer_position/_role_changed" do
  before { def view.current_user = nil }

  it "shows who changed the role and to what" do
    event = create(:event, name: "Hack Club Robotics")
    member = create(:user, full_name: "Jane Member")
    position = create(:organizer_position, event:, user: member)
    activity = PublicActivity::Activity.create!(
      trackable: position, key: "organizer_position.role_changed", owner: create(:user, full_name: "Sam Manager"),
      recipient: member, event_id: event.id, parameters: { from: "member", to: "reader" }
    )

    render partial: "public_activity/organizer_position/role_changed", locals: { activity:, p: {}, current_user: nil }

    expect(Nokogiri::HTML(rendered).text.squish).to include("Sam Manager changed Jane Member's role from member to reader in Hack Club Robotics")
  end
end
