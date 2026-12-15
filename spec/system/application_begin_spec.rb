# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Application start page", type: :system do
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
end
