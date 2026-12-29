# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/g_suite partials", type: :view do
  let(:organizer) { create(:user, full_name: "Morgan Manager") }
  let(:g_suite) { create(:g_suite, domain: "example.org") }

  before { def view.current_user = nil }

  def activity(key, owner: nil, **parameters)
    PublicActivity::Activity.create!(trackable: g_suite, key: "g_suite.#{key}", owner:, event_id: g_suite.event_id, parameters: { domain: "example.org", **parameters })
  end

  def render_activity(activity, current_user: nil)
    render partial: "public_activity/#{activity.key.tr('.', '/')}", locals: { activity:, p: {}, current_user: }
    Nokogiri::HTML(rendered).text.squish
  end

  it "says who set up the domain" do
    expect(render_activity(activity(:create, owner: organizer))).to include("Morgan Manager set up Google Workspace for example.org")
  end

  it "says the domain was verified" do
    expect(render_activity(activity(:verified))).to include("example.org is verified and ready to use with Google Workspace")
  end

  it "says whether the domain failed verification or stopped passing it" do
    expect(render_activity(activity(:verification_error, previously_verified: false))).to include("example.org failed DNS verification")
    expect(render_activity(activity(:verification_error, previously_verified: true))).to include("example.org stopped passing DNS verification")
  end

  it "says why Google Workspace will be revoked" do
    expect(render_activity(activity(:revocation_scheduled, reason: "accounts_inactive"))).to include("Google Workspace for example.org will be revoked because its accounts are inactive")
    expect(render_activity(activity(:revocation_scheduled, reason: "invalid_dns"))).to include("will be revoked because its DNS records are invalid")
    expect(render_activity(activity(:revocation_scheduled, reason: "other"))).not_to include("because")
  end

  {
    account_created: "created",
    account_deleted: "deleted",
    account_suspended: "suspended",
    account_unsuspended: "unsuspended"
  }.each do |key, verb|
    it "says who #{verb} an account" do
      expect(render_activity(activity(key, owner: organizer, address: "jane@example.org"), current_user: organizer))
        .to include("You #{verb} the Google Workspace account jane@example.org")
    end
  end

  it "links to the organization's Google Workspace page" do
    render_activity(activity(:verified))

    expect(rendered).to include(event_g_suite_overview_path(event_id: g_suite.event.slug))
  end

  it "still renders, without the link, after the domain is deleted" do
    row = activity(:account_deleted, owner: organizer, address: "jane@example.org")
    g_suite.update_column(:deleted_at, Time.current)

    text = render_activity(PublicActivity::Activity.find(row.id))

    expect(text).to include("Morgan Manager deleted the Google Workspace account jane@example.org")
    expect(rendered).not_to include("google_workspace")
  end
end
