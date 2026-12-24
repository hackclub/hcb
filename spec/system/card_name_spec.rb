# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Name on cards", type: :system do
  let(:user) { create(:user, full_name: "Fiona Hackworth", phone_number: "+18556254225") }

  def visit_settings
    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(create(:user_session, user:))

    stub_intl_tel_input

    visit edit_user_path(user)
  end

  it "follows the names as they're typed" do
    visit_settings
    expect(page).to have_text("Your name will appear as Fiona Hackworth on cards.")

    fill_in "user_preferred_name", with: "Alexandria Montgomery-Smith"
    expect(page).to have_text("Your name will appear as Alexandria M on cards.")

    fill_in "user_preferred_name", with: "Demon Slayer 69"
    expect(page).to have_text(User::CardName::PROBLEMS[:characters])
    expect(page).to have_no_text("Your name will appear as")

    fill_in "user_preferred_name", with: ""
    fill_in "user_full_name", with: "Fi Hacks"
    expect(page).to have_text("Your name will appear as Fi Hacks on cards.")
  end

  it "stops following the names once one is chosen" do
    visit_settings
    expect(page).to have_no_field("user_card_name")

    find("[data-card-name-target=edit]").click
    expect(page).to have_text("You can change this until your first card is issued.")

    fill_in "user_card_name", with: "Fiona H"
    expect(page).to have_text("Your name will appear as Fiona H on cards.")

    fill_in "user_preferred_name", with: "Demon Slayer"
    expect(page).to have_text("Your name will appear as Fiona H on cards.")
  end
end
