# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Other ways to give", type: :system do
  let(:event) { create(:event, donation_page_enabled: true) }

  before { Flipper.enable(:ways_to_give_2026_12_16, event) }

  describe "the modal on the donation page" do
    let(:selected_tab) { "#ways_to_give [role=tab][aria-selected=true]" }

    it "opens on the tab of the button pressed, and moves between tabs from the keyboard" do
      visit start_donation_donations_path(event)

      click_on "DAF & matching"

      expect(page).to have_css("dialog#ways_to_give[open]")
      expect(page).to have_css(selected_tab, text: "DAF & matching", count: 1)
      boxes = evaluate_script("[...document.querySelectorAll('#ways_to_give [role=tab]')].map(tab => { const { top, bottom } = tab.getBoundingClientRect(); return [top, bottom, getComputedStyle(tab).opacity] })")
      expect(boxes).to all(satisfy { |top, bottom, opacity| bottom - top >= 36 && opacity == "1" })
      expect(boxes.each_cons(2)).to all(satisfy { |(_, bottom), (top, _)| top >= bottom })
      # The other panels keep their space, but aren't shown
      expect(page).to have_css("#ways_to_give [role=tabpanel]", count: 1)
      expect(page).to have_css("#ways_to_give_panel_daf", text: "Donor-advised funds and employer matching")

      find(selected_tab).send_keys(:end)
      expect(page).to have_css(selected_tab, text: "Stock & others", count: 1)
      expect(page).to have_css("#ways_to_give_panel_arranged", text: "Stock, crypto, and others")
      expect(evaluate_script("document.activeElement.id")).to eq("ways_to_give_tab_arranged")

      find(selected_tab).send_keys(:down)
      expect(page).to have_css(selected_tab, text: "Check", count: 1)
      find(selected_tab).send_keys(:up)
      expect(page).to have_css(selected_tab, text: "Stock & others", count: 1)
      find(selected_tab).send_keys(:home)
      expect(page).to have_css(selected_tab, text: "Check", count: 1)

      # The button for another way opens it on that one, not the one it was left on
      find("#ways_to_give [data-modal-close]").click
      expect(page).to have_no_css("dialog#ways_to_give[open]")
      click_on "Request invoice"
      expect(page).to have_css(selected_tab, text: "Request invoice", count: 1)
      expect(page).to have_css("#ways_to_give_panel_invoice")
    end

    it "opens from a link, and still opens after leaving and coming back" do
      visit start_donation_donations_path(event, ways_to_give: true)

      expect(page).to have_css("dialog#ways_to_give[open]")
      # Without the param, so a refresh doesn't open it again
      expect(page).to have_current_path(start_donation_donations_path(event))

      find("#ways_to_give [data-modal-close]").click
      expect(page).to have_no_css("dialog#ways_to_give[open]")
      execute_script("Turbo.visit(#{auth_users_path.to_json})")
      expect(page).to have_current_path(auth_users_path)

      go_back
      expect(page).to have_current_path(start_donation_donations_path(event))
      expect(page).to have_no_css("dialog#ways_to_give[open]")
      click_on "Bank transfer"
      expect(page).to have_css("dialog#ways_to_give[open]")
      expect(page).to have_css(selected_tab, text: "Bank transfer", count: 1)

      refresh
      expect(page).to have_button("Bank transfer")
      expect(page).to have_no_css("dialog#ways_to_give[open]")
    end

    it "wraps a long organization name with no spaces rather than running off a phone screen" do
      event.update!(name: "Supercalifragilisticexpialidocious_Robotics_Team_International")
      page.driver.resize(360, 900)

      visit start_donation_donations_path(event, ways_to_give: true)

      expect(page).to have_css("dialog#ways_to_give[open]")
      # The panel, and the Copy label at the end of each of its details
      rights = evaluate_script("[...document.querySelectorAll('#ways_to_give_panel_check, #ways_to_give_panel_check [data-clipboard-target=label]')].map(el => el.getBoundingClientRect().right)")
      expect(rights.size).to be > 1
      expect(rights).to all(be <= 360)
    end
  end

  describe "the card on the Documents tab" do
    let(:manager) { create(:user) }

    before do
      allow_any_instance_of(Event).to receive_messages(account_number: "111122223333", routing_number: "121145349", bic_code: "CLNOUS66")
      allow_any_instance_of(DocumentPreviewService).to receive(:run).and_return("PNG") # the thumbnails
      create(:organizer_position, event:, user: manager, role: :manager, first_time: false)
      sign_in(manager)
      visit event_documents_path(event)
    end

    it "asks a manager before opening the PDF with bank details in it" do
      find("a#ways-to-give").click

      within ".swal-overlay--show-modal" do
        expect(page).to have_text("This PDF includes bank details")
        expect(page).to have_text("account and routing numbers, so only send it to people you trust.")
        click_on "Cancel"
      end

      expect(page).to have_no_css(".swal-overlay--show-modal")
      expect(page).to have_current_path(event_documents_path(event))

      # Headless Chrome can't show a PDF, so the link is pointed at a page to see that it's followed
      execute_script("document.querySelector('a#ways-to-give').href = #{event_documents_path(event, followed: true).to_json}")
      find("a#ways-to-give").click
      within(".swal-overlay--show-modal") { click_on "Open PDF" }

      expect(page).to have_current_path(event_documents_path(event, followed: true))
    end
  end

  describe "the Share modal" do
    let(:manager) { create(:user) }

    before do
      create(:organizer_position, event:, user: manager, role: :manager, first_time: false)
      sign_in(manager)
    end

    it "shows one tab at a time, starting over on the link each time it opens" do
      visit event_donation_overview_path(event)
      find("button[data-modal=share_donation_page]").click

      within "#share_donation_page" do
        expect(page).to have_css("button.active", text: "Link", count: 1)
        expect(page).to have_no_link("Download PDF")

        click_on "PDF"
        expect(page).to have_css("button.active", text: "PDF", count: 1)
        expect(page).to have_link("Download PDF")

        find("[data-modal-close]").click
      end

      expect(page).to have_no_css("dialog#share_donation_page[open]")
      find("button[data-modal=share_donation_page]").click

      within "#share_donation_page" do
        expect(page).to have_css("button.active", count: 1)
        expect(page).to have_css("button.active", text: "Link")
        expect(page).to have_no_link("Download PDF")
      end
    end

    it "keeps all five tabs within reach on a narrow phone" do
      event.update!(is_public: true)
      page.driver.resize(320, 800)
      visit event_donation_overview_path(event)
      find("button[data-modal=share_donation_page]").click

      within "#share_donation_page" do
        expect(page).to have_css("button[data-tabs-target=btn]", count: 5)
        # The last tab is on screen, once the row is scrolled to its end if a font is too wide for them all to fit
        right = evaluate_script("(pdf => { pdf.parentElement.scrollLeft = pdf.parentElement.scrollWidth; return pdf.getBoundingClientRect().right })(document.querySelector('#share_donation_page button#pdf'))")
        expect(right).to be <= 320

        click_on "PDF"
        expect(page).to have_css("button.active", text: "PDF", count: 1)
        expect(page).to have_link("Download PDF")
      end
    end
  end
end
