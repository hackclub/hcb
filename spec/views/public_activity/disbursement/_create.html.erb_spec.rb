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

# Rendered the way Turbo broadcasts do: outside a request, with the viewer
# passed as a local.
RSpec.describe "public_activity/disbursement/_create" do
  let(:destination) { create(:event, name: "Hack The Seas", is_public: false) }
  let(:source) { create(:event, name: "Quiet Org", slug: "hand-picked-slug", is_public: false) }
  let(:disbursement) { create(:disbursement, source_event: source, event: destination, amount: 12_34) }

  def broadcast_to(user, key)
    activity = PublicActivity::Activity.create!(trackable: disbursement, key:, owner: create(:user), event_id: source.id, recipient: destination)
    html = ApplicationController.render(partial: "public_activity/activity", formats: [:html], locals: { activity:, current_user: user })
    Nokogiri::HTML(html)
  end

  def org_links(page) = page.css("a").map { |a| a["href"] } & ["/#{source.slug}", "/#{destination.slug}"]

  %w[disbursement.create disbursement.rejected].each do |key|
    describe "a broadcast #{key} activity" do
      it "links only the organization the user it's sent to can open" do
        organizer = create(:user)
        create(:organizer_position, user: organizer, event: destination)

        page = broadcast_to(organizer, key)

        expect(page.text.squish).to include("from Quiet Org to Hack The Seas")
        expect(org_links(page)).to eq(["/#{destination.slug}"])
      end

      it "links both organizations for an auditor it's sent to" do
        expect(org_links(broadcast_to(create(:user, :make_auditor), key))).to eq(["/#{source.slug}", "/#{destination.slug}"])
      end
    end
  end
end
