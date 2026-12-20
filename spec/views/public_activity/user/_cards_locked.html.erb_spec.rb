# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/user/_cards_locked" do
  let(:user) { create(:user, full_name: "Jane Doe") }
  let(:auditor) { create(:user, :make_admin, full_name: "Audrey Auditor") }
  let(:system_user) { create(:user, email: User::SYSTEM_USER_EMAIL) }

  def activity(**parameters)
    PublicActivity::Activity.create!(trackable: user, key: "user.cards_locked", owner: system_user, recipient: user, parameters:)
  end

  def render_for(activity, viewer)
    render partial: "public_activity/user/cards_locked", locals: { activity: activity.reload, p: {}, current_user: viewer }
    Nokogiri::HTML(rendered)
  end

  it "tells the cardholder how many receipts are overdue and links to their inbox" do
    html = render_for(activity(overdue_count: 3), user)

    expect(html.text.squish).to include("Your cards were locked because 3 receipts are overdue")
    expect(html.css("a").map { |a| a["href"] }).to include(my_inbox_path)
  end

  it "uses the singular for one receipt" do
    expect(render_for(activity(overdue_count: 1), user).text.squish).to include("because 1 receipt is overdue")
  end

  it "doesn't name HCB as the one who locked them" do
    expect(render_for(activity(overdue_count: 3), user).text).not_to include(system_user.name)
  end

  it "names the cardholder to an auditor, without linking the auditor's own inbox" do
    html = render_for(activity(overdue_count: 2), auditor)

    expect(html.text.squish).to include("Jane Doe's cards were locked because 2 receipts are overdue")
    expect(html.css("a").map { |a| a["href"] }).not_to include(my_inbox_path)
  end
end
