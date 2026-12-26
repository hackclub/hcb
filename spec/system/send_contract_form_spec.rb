# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Send a contract form", type: :system do
  let_it_be(:admin) { create(:user, :make_admin) }
  let_it_be(:event) { create(:event) }

  before { sign_in(admin) }

  # Each label should act on the field in its own modal, not another person's
  def expect_labels_to_stay_in_modal(invite)
    find("[data-modal='send_contract_#{invite.id}']").click

    within "#send_contract_#{invite.id}" do
      find("label", text: "include the onboarding videos").click
      expect(page).to have_checked_field("include_videos")

      find("label", text: "Cosigned by").click
      expect(page).to have_css("[name=cosigner_email]:focus")
    end
  end

  ["grid", "list"].each do |view|
    it "keeps each member's labels to their own form in the #{view} view" do
      invites = create_list(:organizer_position_invite, 2, :accepted, event:)

      invites.each do |invite|
        visit event_team_path(event, view:)
        expect_labels_to_stay_in_modal(invite)
      end
    end
  end

  it "keeps each pending invite's labels to its own form" do
    invites = create_list(:organizer_position_invite, 2, event:)

    invites.each do |invite|
      visit event_team_path(event)
      expect_labels_to_stay_in_modal(invite)
    end
  end
end
