# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Login page", type: :system do
  it "keeps one way to switch between sign-in and sign-up at each screen size without losing the destination" do
    original_size = page.current_window.size
    visit auth_users_path(return_to: "/my/settings/security")

    [original_size, [390, 844]].each do |size|
      page.current_window.resize_to(*size)
      expect(page).to have_link("Sign up", count: 1)
      click_link "Sign up"
      expect(page).to have_link("Sign in", count: 1)
      click_link "Sign in"
      expect(page).to have_current_path(auth_users_path(return_to: "/my/settings/security"))
    end
  ensure
    page.current_window.resize_to(*original_size) if original_size
  end

  it "opens the logo menu on right click and closes it on an outside click" do
    visit auth_users_path

    find("[data-menu-target=toggle]").right_click
    expect(page).to have_link("Brand guidelines")

    find_field("email").click
    expect(page).to have_no_link("Brand guidelines")
  end
end
