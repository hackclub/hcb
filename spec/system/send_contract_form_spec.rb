# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Send a contract form", type: :system do
  let_it_be(:admin) { create(:user, :make_admin) }
  let_it_be(:event) { create(:event) }

  before { sign_in(admin) }

  # The form opens from Owner in the person's role menu
  def open_contract_form(invite)
    owner = find("[data-modal='send_contract_#{invite.id}']", visible: false)
    menu = owner.ancestor("[data-controller='menu']")
    (menu.matches_css?("[data-menu-target='toggle']") ? menu : menu.find("[data-menu-target='toggle']", match: :first)).click
    # The menu moves its content when it opens, so look for it again
    find("[data-modal='send_contract_#{invite.id}']").click
  end

  # Each label should act on the field in its own modal, not another person's
  def expect_labels_to_stay_in_modal(invite)
    open_contract_form(invite)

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
