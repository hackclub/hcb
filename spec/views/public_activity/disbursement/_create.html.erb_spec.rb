# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/disbursement/_create" do
  let(:manager) { create(:user, full_name: "Sam Manager") }
  let(:event) { create(:event, name: "Hack Club HQ") }
  let(:grantee) { create(:user, full_name: "Jane Grantee") }
  let(:card_grant) { create(:card_grant, event:, user: grantee, email: grantee.email) }

  before do
    allow_any_instance_of(CardGrant).to receive(:transfer_money)
    allow_any_instance_of(CardGrant).to receive(:send_email)
    def view.current_user = nil

    # View specs have no controller behind `allowed_to?`.
    without_partial_double_verification do
      allow(view).to receive(:allowed_to?).and_return(true)
    end
  end

  def render_activity(disbursement)
    activity = PublicActivity::Activity.create!(trackable: disbursement, key: "disbursement.create", owner: manager, event_id: event.id)
    # Rendered as the feed loads it, so the preload is exercised too.
    activity = PublicActivity::Activity.where(id: activity.id).preloaded_for_feed.sole
    render partial: "public_activity/disbursement/create", locals: { activity:, p: {}, current_user: nil }
    Nokogiri::HTML(rendered)
  end

  it "says which grant a top-up went to" do
    html = render_activity(create(:disbursement, event:, source_event: event, amount: 20_00, destination_subledger: card_grant.subledger))

    expect(html.text.squish).to include("Sam Manager sent a $20.00 top-up from Hack Club HQ to a card grant for Jane Grantee")
    expect(html.css("a").map { |a| a["href"] }).to include(card_grant_path(card_grant))
  end

  it "says which grant money was returned from" do
    html = render_activity(create(:disbursement, event:, source_event: event, amount: 20_00, source_subledger: card_grant.subledger))

    expect(html.text.squish).to include("Sam Manager returned $20.00 to Hack Club HQ from a card grant for Jane Grantee")
  end
end
