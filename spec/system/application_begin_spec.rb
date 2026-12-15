# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Application start page", type: :system do
  it "shows the project description for the selected age" do
    visit new_application_path

    expect(page).to have_no_css(".app-begin__hint")
    choose "Over 18"
    expect(page).to have_css(".app-begin__hint", text: "For adult-led, college, or youth-serving projects. Your organization operates")
    choose "18 or under"
    expect(page).to have_css(".app-begin__hint", text: "For teen-led projects. Teen-led clubs")
    expect(page).to have_css(".app-begin__hint", count: 1)
  end

  it "keeps the testimonials readable and skips hidden biography links when tabbing" do
    visit new_application_path

    expect(page).to have_css("figure > blockquote", count: 2)
    all("figure").each do |testimonial|
      within(testimonial) do
        author = find("summary")
        author.click
        expect(page).to have_css("details[open] a")

        author.send_keys(:enter, :tab)
        expect(page).to have_css("figcaption a:focus[href^='https://hcb.hackclub.com/']")
        expect(page).to have_no_css("details[open]")
      end
    end
  end

  it "rotates six funders at a time with pause and next controls" do
    visit new_application_path

    within(".app-begin__funders") do
      expect(page).to have_css("#funder-wall > li", count: 6)

      click_button "Pause logo rotation"
      expect(page).to have_button("Play logo rotation")
      expect(page).to have_no_button("Pause logo rotation")
      first_six = all("#funder-wall img:not([aria-hidden])").map { |img| img[:alt] }

      click_button "Show next funders"
      expect(page).to have_css("#funder-wall > li", count: 6)
      next_six = all("#funder-wall img").map { |img| img[:alt] }
      expect(next_six & first_six).to be_empty
      expect(find("[role=status]", visible: :all).text(:all)).to eq("Showing #{next_six.join(", ")}.")

      click_button "Play logo rotation"
      expect(page).to have_button("Pause logo rotation")
    end
  end
end
