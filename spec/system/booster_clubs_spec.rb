# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Booster clubs landing page", type: :system do
  it "uses native smooth scrolling for in-page links and respects reduced motion" do
    visit booster_clubs_path

    scroll_behavior = "getComputedStyle(document.scrollingElement).scrollBehavior"
    expect(page.evaluate_script(scroll_behavior)).to eq("smooth")
    expect(page).to have_no_css('a[href^="#"]:not([data-turbo="false"], [data-turbo="false"] a)', visible: :all)

    page.driver.browser.page.command("Emulation.setEmulatedMedia", features: [{ name: "prefers-reduced-motion", value: "reduce" }])
    expect(page.evaluate_script(scroll_behavior)).to eq("auto")
  ensure
    page.driver.browser.page.command("Emulation.setEmulatedMedia", features: [])
  end
end
