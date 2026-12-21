# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/event/_update" do
  let(:manager) { create(:user, full_name: "Morgan Manager") }
  let(:event) { create(:event) }

  before { def view.current_user = nil }

  def render_changes(changes, **parameters)
    activity = PublicActivity::Activity.create!(trackable: event, key: "event.update", owner: manager, event_id: event.id, parameters: { changes:, **parameters })
    render partial: "public_activity/event/update", locals: { activity:, p: {}, current_user: nil }
    Nokogiri::HTML(rendered).at_css("span").text.squish
  end

  {
    { "is_public" => [false, true] }                                    => "made the org's finances public",
    { "is_public" => [true, false] }                                    => "made the org's finances private",
    { "financially_frozen" => [false, true] }                           => "froze the org's finances",
    { "financially_frozen" => [true, false] }                           => "unfroze the org's finances",
    { "donation_page_enabled" => [false, true] }                        => "turned the donation page on",
    { "donation_page_enabled" => [true, false] }                        => "turned the donation page off",
    { "reimbursements_require_organizer_peer_review" => [false, true] } => "turned peer review for reimbursements on",
    { "reimbursements_require_organizer_peer_review" => [true, false] } => "turned peer review for reimbursements off",
    { "merchant_lock" => "changed" }                                    => "changed grant spending restrictions",
    { "name" => ["Old name", "New name"] }                              => "renamed the org from Old name to New name",
    { "slug" => ["old-slug", "new-slug"] }                              => "changed the org's URL to /new-slug"
  }.each do |changes, phrase|
    it "says #{phrase.inspect}" do
      expect(render_changes(changes)).to eq("Morgan Manager #{phrase}")
    end
  end

  it "names plans by their label" do
    text = render_changes({ "plan" => [Event::Plan::Standard.name, Event::Plan::Terminated.name] })

    expect(text).to eq("Morgan Manager changed the plan from #{Event::Plan::Standard.new.label} to #{Event::Plan::Terminated.new.label}")
  end

  it "mentions grant spending restrictions once however many locks changed" do
    text = render_changes({ "merchant_lock" => "changed", "category_lock" => "changed", "keyword_lock" => "changed" })

    expect(text.scan("changed grant spending restrictions").size).to eq(1)
  end

  it "joins every change into one sentence" do
    text = render_changes(
      { "plan" => [Event::Plan::Standard.name, Event::Plan::Terminated.name], "financially_frozen" => [false, true], "is_public" => [true, false] },
      via_plan: true
    )

    expect(text).to eq("Morgan Manager changed the plan from #{Event::Plan::Standard.new.label} to #{Event::Plan::Terminated.new.label}, froze the org's finances, and made the org's finances private")
  end
end
