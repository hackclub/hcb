# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Turbo-stream flashes", type: :sysytem do
  let_it_be(:user) { create(:user, phone_number: "+18556254225") }

  before { sign_in(user) }

  { "desktop" => [1400, 900], "phone" => [390, 844] }.each do |name, (width, height)|
    it "shows on #{name}" do
      page.driver.resize(width, height)
      visit my_inbox_path
      click_on "Choose an email address"
      find("[aria-label='Activate this address']").click

      expect(page).to have_text("Address activated!")
      expect(page).to have_css("#flash-container", count: 1, visible: :all)
      expect(page).to have_css("#flash-container-mobile", count: 1, visible: :all)
    end
  end
end

