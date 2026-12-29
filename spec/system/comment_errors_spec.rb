# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Posting a comment that can't be saved", type: :system do
  let(:user) { create(:user, phone_number: "+18556254225") }
  let(:event) { create(:event, :with_positive_balance) }
  let(:hcb_code) { event.canonical_transactions.sole.local_hcb_code }
  let(:ledger_item) { hcb_code.reload.ledger_item }
  let(:comments) { ledger_item.comments }
  let(:errors) { "#comment_errors_ledger_item_#{ledger_item.id}" }

  before do
    create(:organizer_position_invite, :accepted, event:, user:)
    event.organizer_positions.find_by!(user:).update!(first_time: false)
    sign_in(user)
    visit hcb_code_path(hcb_code)
  end

  it "shows the error in the form, which can then be sent" do
    find_field("comment_textarea").send_keys([:control, :enter])

    expect(page).to have_css(errors, text: "Content can't be blank")
    expect(page).to have_css("#comments")

    fill_in "comment_textarea", with: "Looks good"
    click_on "Add comment"

    expect(page).to have_css("#comments", text: "Looks good")
    expect(page).to have_no_css(errors, text: "Content can't be blank")
    expect(comments.count).to eq(1)
  end

  it "keeps what was written" do
    allow_any_instance_of(Comment).to receive(:save) { |comment| comment.errors.add(:file, "is too big") && false }

    fill_in "comment_textarea", with: "Here's the receipt"
    click_on "Add comment"

    expect(page).to have_css(errors, text: "File is too big")
    expect(page).to have_field("comment_textarea", with: "Here's the receipt")
  end
end
