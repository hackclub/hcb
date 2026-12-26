# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/card_grant" do
  let(:manager) { create(:user, full_name: "Sam Manager") }
  let(:grantee) { create(:user, full_name: "Jane Grantee", email: "jane@example.com") }
  let(:event) { create(:event, name: "Hack Club HQ") }
  let(:card_grant) do
    create(:card_grant, event:, user: grantee, email: grantee.email, amount_cents: 50_00)
  end
  let(:can_view_email) { true }

  before do
    allow_any_instance_of(CardGrant).to receive(:transfer_money)
    allow_any_instance_of(CardGrant).to receive(:send_email)
    def view.current_user = nil

    # View specs have no controller behind `allowed_to?`.
    without_partial_double_verification do
      allow(view).to receive(:allowed_to?).and_return(true)
      allow(view).to receive(:allowed_to?).with(:view_email?, anything).and_return(can_view_email)
    end
  end

  def render_activity(action, owner:)
    activity = PublicActivity::Activity.create!(trackable: card_grant, key: "card_grant.#{action}", owner:, recipient: card_grant.user, event_id: event.id)
    render partial: "public_activity/card_grant/#{action}", locals: { activity:, p: {}, current_user: nil }
    Nokogiri::HTML(rendered)
  end

  it "shows who cancelled the grant and who it was for" do
    html = render_activity("cancelled", owner: manager)

    expect(html.text.squish).to include("Sam Manager cancelled a $50.00 card grant on Hack Club HQ for Jane Grantee")
    expect(html.css("a").map { |a| a["href"] }).to include(card_grant_path(card_grant))
  end

  it "doesn't repeat the grantee when they cancelled it themselves" do
    expect(render_activity("cancelled", owner: grantee).text.squish).to include("Jane Grantee cancelled a $50.00 card grant on Hack Club HQ")
    expect(rendered).not_to include("for Jane Grantee")
  end

  it "says HCB cancelled a grant cancelled by the system user" do
    system_user = create(:user, email: User::SYSTEM_USER_EMAIL)
    allow(User).to receive(:system_user).and_return(system_user)
    stub_const("User::SYSTEM_USER_ID", system_user.id)

    expect(render_activity("cancelled", owner: system_user).text.squish).to include("HCB cancelled a $50.00 card grant")
  end

  it "shows an expiry with no owner" do
    expect(render_activity("expired", owner: nil).text.squish).to include("A $50.00 card grant on Hack Club HQ for Jane Grantee expired")
  end

  it "shows who converted the grant" do
    expect(render_activity("converted_to_reimbursement", owner: grantee).text.squish).to include("Jane Grantee converted a $50.00 card grant on Hack Club HQ into a reimbursement report")
  end

  context "when the viewer can't see the grantee's email" do
    let(:can_view_email) { false }
    let(:grantee) { create(:user, full_name: nil, preferred_name: nil, email: "nameless@example.com") }

    it "never shows the email" do
      render_activity("cancelled", owner: manager)

      expect(rendered).not_to include("nameless@example.com")
    end
  end
end
