# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/payroll_position partials" do
  let(:organizer) { create(:user, full_name: "Orla Organizer") }
  let(:payee) { create(:payee, display_name: "Jane Doe", email: "jane@example.com") }
  let(:position) { create(:payroll_position, payee:, title: "Designer", rate_cents: 12_345) }

  before do
    def view.current_user = nil
  end

  def render_activity(key, owner: nil, parameters: {})
    activity = PublicActivity::Activity.create!(trackable: position, key: "payroll_position.#{key}", owner:, event_id: payee.event.id, parameters:)
    render partial: "public_activity/payroll_position/#{key}", locals: { activity:, p: {}, current_user: create(:user) }
    Nokogiri::HTML(rendered).text.squish
  end

  it "describes a new position" do
    expect(render_activity(:create, owner: organizer)).to include("Orla Organizer drafted a contract for Jane Doe as Designer")
  end

  it "describes a finished onboarding without an owner" do
    text = render_activity(:onboarded)

    expect(text).to include("Jane Doe finished onboarding as Designer")
    expect(text).to include("can now be paid")
    expect(text).not_to include("A user")
  end

  it "describes terminating an active contract" do
    text = render_activity(:terminated, owner: organizer, parameters: { from: "onboarded" })

    expect(text).to include("Orla Organizer terminated Jane Doe's contract as Designer")
    expect(text).not_to include("discarded")
  end

  it "calls ending a draft a discard, not a termination" do
    %w[draft under_review].each do |from|
      text = render_activity(:terminated, owner: organizer, parameters: { from: })

      expect(text).to include("Orla Organizer discarded the draft contract for Jane Doe")
      expect(text).not_to include("terminated")
    end
  end

  it "describes an expired contract without an owner" do
    text = render_activity(:expired)

    expect(text).to include("Jane Doe's contract as Designer")
    expect(text).to include("ended")
    expect(text).not_to include("A user")
  end

  it "describes a rejected contract without an owner" do
    text = render_activity(:rejected)

    expect(text).to include("Jane Doe's contract as Designer")
    expect(text).to include("was rejected")
    expect(text).not_to include("A user")
  end

  it "never shows the rate or the payee's email" do
    %i[create onboarded expired rejected].each do |key|
      text = render_activity(key, owner: organizer)

      expect(text).not_to include("123.45")
      expect(text).not_to include("jane@example.com")
    end
  end

  # Discord::ProcessNotificationJob posts this same HTML to the org's Discord.
  it "renders outside a request, as the Discord copy does, without the rate or email" do
    %w[create onboarded terminated expired rejected].each do |key|
      activity = PublicActivity::Activity.create!(trackable: position, key: "payroll_position.#{key}", owner: organizer, event_id: payee.event.id, parameters: { from: "onboarded" })

      html = ApplicationController.renderer.render(partial: "public_activity/activity", locals: { activity:, current_user: create(:user) })

      expect(html).to include("Jane Doe")
      expect(html).not_to include("123.45")
      expect(html).not_to include("jane@example.com")
    end
  end

  it "links each row to the position" do
    render_activity(:onboarded)

    expect(Nokogiri::HTML(rendered).css("a").map { |a| a["href"] }).to include(payroll_position_path(position))
  end

  it "has the payee preloaded in the feed" do
    PublicActivity::Activity.create!(trackable: position, key: "payroll_position.onboarded", event_id: payee.event.id)

    trackable = PublicActivity::Activity.where(trackable: position).preloaded_for_feed.sole.trackable

    expect(trackable.association(:payee)).to be_loaded
    expect(trackable.association(:event)).to be_loaded
  end
end
