# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/user/_cards_unlocked" do
  let(:user) { create(:user, full_name: "Jane Doe") }
  let(:admin) { create(:user, :make_admin, full_name: "Sam Admin") }

  before do
    allow_any_instance_of(User).to receive(:assumed_timezone).and_return("America/New_York")
  end

  def activity(owner: nil, **parameters)
    PublicActivity::Activity.create!(trackable: user, key: "user.cards_unlocked", owner:, recipient: user, parameters:)
  end

  def render_for(activity, viewer)
    render partial: "public_activity/user/cards_unlocked", locals: { activity: activity.reload, p: {}, current_user: viewer }
    Nokogiri::HTML(rendered).text.squish
  end

  it "tells the cardholder their receipts unlocked them, without crediting anyone" do
    text = render_for(activity(reason: "receipts", suppressed_until: nil), user)

    expect(text).to include("Your cards were unlocked because your receipts are in")
    expect(text).not_to include("A user")
  end

  it "doesn't credit receipts when the feature was switched off" do
    text = render_for(activity(reason: "disabled", suppressed_until: nil), user)

    expect(text).to include("Your cards were unlocked")
    expect(text).not_to include("receipts")
  end

  it "credits the admin for a suppression, with the date it ends" do
    suppressed_until = Time.zone.parse("2026-12-20 18:00:00 UTC").iso8601

    expect(render_for(activity(owner: admin, reason: "suppressed", suppressed_until:), user))
      .to include("Sam Admin unlocked your cards until Dec 20")
  end

  it "shows the suppression's end date in the cardholder's timezone" do
    # 3am UTC on Dec 21 is still Dec 20 in New York.
    suppressed_until = Time.zone.parse("2026-12-21 03:00:00 UTC").iso8601

    expect(render_for(activity(owner: admin, reason: "suppressed", suppressed_until:), user)).to include("until Dec 20")
  end

  it "names the cardholder to the admin who suppressed it" do
    suppressed_until = Time.zone.parse("2026-12-20 18:00:00 UTC").iso8601

    expect(render_for(activity(owner: admin, reason: "suppressed", suppressed_until:), admin))
      .to include("You unlocked Jane Doe's cards until Dec 20")
  end

  it "doesn't fall back to a placeholder when a suppression unlock has no owner" do
    suppressed_until = Time.zone.parse("2026-12-20 18:00:00 UTC").iso8601
    text = render_for(activity(reason: "suppressed", suppressed_until:), user)

    expect(text).to include("Your cards were unlocked until Dec 20")
    expect(text).not_to include("A user")
  end

  it "names the cardholder to an auditor" do
    expect(render_for(activity(reason: "receipts", suppressed_until: nil), admin))
      .to include("Jane Doe's cards were unlocked because Jane Doe's receipts are in")
  end
end
