# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Mentioning someone in a comment from a popover", type: :system do
  let_it_be(:user) { create(:user, full_name: "Orpheus Dino", phone_number: "+18556254225") }
  let_it_be(:event) { create(:event, :with_positive_balance) }
  let(:popover) { "#shared_popover" }
  let(:suggestion) { "#{popover} text-expander .mention-suggestion" }

  def type_mention
    click_on "TEST DONATION"
    expect(page).to have_css("#{popover} text-expander textarea")
    find("#{popover} text-expander textarea").send_keys("Hi @orph")
  end

  before_all do
    create(:organizer_position_invite, :accepted, event:, user:)
    event.organizer_positions.find_by!(user:).update!(first_time: false)
  end

  it "suggests people in the admin redesign" do
    Flipper.enable(Admin::SidebarLayout::FLAG, user)
    sign_in(user)
    visit event_transactions_path(event)

    type_mention

    expect(page).to have_css(suggestion, text: "Orpheus D")
    find(suggestion, text: "Orpheus D").click
    expect(page).to have_field("comment_textarea", with: /\AHi @#{Regexp.escape(user.email)}/)
  end

  it "is unchanged without the admin redesign" do
    sign_in(user)
    visit event_transactions_path(event)

    type_mention

    expect(page).to have_no_css(suggestion)
  end
end
