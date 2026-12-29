# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/organizer_position/_destroy" do
  let(:event) { create(:event, name: "Hack Club Robotics") }
  let(:member) { create(:user, full_name: "Jane Member") }
  let(:position) { create(:organizer_position, event:, user: member) }

  before { def view.current_user = nil }

  def render_for(owner)
    position.destroy!
    activity = PublicActivity::Activity.create!(trackable: position, key: "organizer_position.destroy", owner:, recipient: member, event_id: event.id).reload

    render partial: "public_activity/organizer_position/destroy", locals: { activity:, p: {}, current_user: nil }

    Nokogiri::HTML(rendered).text.squish
  end

  it "shows who removed the member, after the position is soft deleted" do
    text = render_for(create(:user, full_name: "Sam Manager"))

    expect(text).to include("Sam Manager removed Jane Member from Hack Club Robotics")
  end

  it "says the member left when they removed themselves" do
    text = render_for(member)

    expect(text).to include("Jane Member left Hack Club Robotics")
  end
end
