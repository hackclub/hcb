# frozen_string_literal: true

require "rails_helper"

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
