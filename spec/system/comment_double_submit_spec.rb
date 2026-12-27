# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Posting a comment twice by accident", type: :system do
  let(:user) { create(:user, phone_number: "+18556254225") }
  let(:event) { create(:event, :with_positive_balance) }
  let(:hcb_code) { event.canonical_transactions.sole.local_hcb_code }
  let(:comments) { hcb_code.reload.ledger_item.comments }

  def send_with_keyboard = find_field("comment_textarea").send_keys([:control, :enter])

  before do
    create(:organizer_position_invite, :accepted, event:, user:)
    event.organizer_positions.find_by!(user:).update!(first_time: false)
    sign_in(user)
  end

  context "on the transaction's page" do
    before { visit hcb_code_path(hcb_code) }

    it "posts once when Cmd+Enter is pressed twice" do
      fill_in "comment_textarea", with: "Looks good"
      send_with_keyboard
      send_with_keyboard

      expect(page).to have_css("#comments", text: "Looks good")
      expect(page).to have_field("comment_textarea", with: "")
      page.driver.wait_for_network_idle
      expect(comments.count).to eq(1)
    end

    it "posts once when the button is clicked again before the page updates" do
      fill_in "comment_textarea", with: "Looks good"
      # Turbo turns the button back on once the response arrives, before it
      # renders the page
      execute_script(<<~JS)
        const form = document.getElementById('comment_textarea').form
        form.addEventListener('turbo:submit-end', () => {
          form.querySelector('button[type=submit]').click()
        }, { once: true })
      JS
      click_on "Add comment"

      expect(page).to have_css("#comments", text: "Looks good")
      expect(page).to have_field("comment_textarea", with: "")
      page.driver.wait_for_network_idle
      expect(comments.count).to eq(1)
    end

    it "posts another comment after the first" do
      fill_in "comment_textarea", with: "First"
      send_with_keyboard
      expect(page).to have_css("#comments", text: "First")
      expect(page).to have_field("comment_textarea", with: "")

      fill_in "comment_textarea", with: "Second"
      send_with_keyboard
      expect(page).to have_css("#comments", text: "Second")

      expect(comments.map(&:content)).to contain_exactly("First", "Second")
    end
  end

  context "in the transaction's popover" do
    before do
      visit event_transactions_path(event)
      click_on "TEST DONATION"
    end

    it "posts once when Cmd+Enter is pressed twice" do
      within("#shared_popover") do
        fill_in "comment_textarea", with: "Looks good"
        send_with_keyboard
        send_with_keyboard

        expect(page).to have_css("#comments", text: "Looks good")
        expect(page).to have_field("comment_textarea", with: "")
      end
      page.driver.wait_for_network_idle
      expect(comments.count).to eq(1)
    end
  end
end
