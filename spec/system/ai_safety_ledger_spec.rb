# frozen_string_literal: true

require "rails_helper"

RSpec.describe "AI safety example ledger", type: :system do
  let(:popover) { "#ais_ledger_popover" }

  before do
    visit ai_safety_path
  end

  it "opens the slide-over transaction popover with details, receipt, and comment" do
    click_button "LAMBDA LABS · H100 CLUSTER"

    expect(page).to have_css("#{popover}[open]")
    expect(page).to have_css(popover, style: { translate: "none", opacity: "1" })
    within(popover) do
      expect(page).to have_css("#ais_ledger_popover_title", text: "Card charge of $12,400.00")
      expect(page).to have_text("Purchase at Lambda Labs for $12,400.00")
      expect(page).to have_text("Ananya Krishnan")
      expect(page).to have_text("lambda-labs-inv-8841.pdf")
      expect(page).to have_text("Q4 H100 cluster block")
      find(".modal__close").click
    end

    expect(page).to have_no_css("#{popover}[open]", visible: :all)

    click_button "UK EOR Payroll · London Team"
    within(popover) do
      expect(page).to have_css("#ais_ledger_popover_title", text: "Wise transfer for $14,800.00")
      expect(page).to have_text("£11,680.00 GBP")
      expect(page).to have_text("United Kingdom")
      expect(page).to have_text("uk-eor-payroll-nov-2026.pdf")
    end

    page.driver.browser.keyboard.type(:escape)
    expect(page).to have_no_css("#{popover}[open]", visible: :all)
  end

  it "filters example transactions by search query and filter menu" do
    within(".ais-ledger") do
      expect(page).to have_css("tr.ais-ledger__row", count: 12)

      search = find("input[aria-label='Search example transactions']")
      search.click
      expect(search).to match_css(":focus", style: { "outline-style" => "none" })
      expect(page).to have_css(".ais-ledger__search:focus-within", style: { "box-shadow" => /inset/ })
      search.fill_in(with: "anthropic")
      expect(page).to have_css("button[aria-label='Search']")
      expect(page).to have_css("tr.ais-ledger__row", count: 12)
      search.send_keys(:enter)
      expect(page).to have_css("tr.ais-ledger__row", count: 1)
      expect(page).to have_text("ANTHROPIC API")

      find("button[aria-label='Clear search']").click
      expect(page).to have_css("tr.ais-ledger__row", count: 12)

      find("button[aria-label='Add filter']").click
      click_button "Payroll"
      expect(page).to have_css("tr.ais-ledger__row", count: 2)
      expect(page).to have_text("US Payroll · Biweekly (Gusto)")
      expect(page).to have_text("UK EOR Payroll · London Team")

      find("button[aria-label='Remove filter']").click
      expect(page).to have_css("tr.ais-ledger__row", count: 12)
    end
  end

  it "opens a deep-linked FAQ item on load and hashchange" do
    visit "about:blank"
    visit ai_safety_path(anchor: "how-fast")
    expect(page).to have_css("details#how-fast[open]")

    page.execute_script("window.location.hash = '#cost'")
    expect(page).to have_css("details#cost[open]")
  end
end
