# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Opening a transparent organization while signed out", type: :system do
  it "shows the page of an approved organization" do
    event = create(:event, is_public: true)

    visit event_path(event)

    expect(page).to have_current_path(event_path(event))
    expect(page).to have_text(event.name)
  end

  it "turns visitors away from an organization in demo mode" do
    event = create(:event, :demo_mode, is_public: true)

    visit event_path(event)

    expect(page).to have_text("We couldn’t find that organization!")
    expect(page).to have_no_current_path(event_path(event))
    expect(page).to have_no_text(event.name)
  end
end
