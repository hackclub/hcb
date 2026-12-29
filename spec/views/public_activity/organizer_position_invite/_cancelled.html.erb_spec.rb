# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/organizer_position_invite/_cancelled" do
  before { def view.current_user = nil }

  it "describes the invite" do
    event = create(:event, name: "Hack Club Robotics")
    invitee = create(:user, full_name: "Jane Member")
    manager = create(:user, full_name: "Sam Manager")
    invite = create(:organizer_position_invite, event:, user: invitee, sender: manager)
    activity = PublicActivity::Activity.create!(trackable: invite, key: "organizer_position_invite.cancelled", owner: manager, recipient: invitee, event_id: event.id)

    render partial: "public_activity/organizer_position_invite/cancelled", locals: { activity:, p: {}, current_user: nil }

    expect(Nokogiri::HTML(rendered).text.squish).to include("Sam Manager canceled Jane Member's invitation to Hack Club Robotics")
  end
end
