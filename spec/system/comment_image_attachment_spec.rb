# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Comment attachments", type: :system do
  let_it_be(:user) { create(:user, phone_number: "+18556254225") }
  let_it_be(:event) { create(:event, :with_positive_balance) }
  let(:hcb_code) { event.canonical_transactions.sole.local_hcb_code }

  before_all do
    create(:organizer_position_invite, :accepted, event:, user:)
  end

  before { sign_in(user) }

  def comment_with(path, content_type:)
    item = hcb_code.ledger_item || hcb_code
    create(:comment, commentable: item, user:, content: "Approval").tap do |comment|
      comment.file.attach(io: File.open(path), filename: File.basename(path), content_type:)
    end
  end

  it "shows an image inline, linked to the original" do
    comment_with(file_fixture("receipt.png"), content_type: "image/png")
    visit hcb_code_path(hcb_code)

    image = find(".comment__image img[alt='receipt.png']")
    image.scroll_to(image, align: :center)
    expect(page).to have_css(".comment__image img") { |img| img.evaluate_script("this.complete && this.naturalWidth > 0") }
    expect(image.evaluate_script("this.clientHeight")).to be <= 320
    expect(page).to have_no_link("📎 attachment")
    page.save_screenshot(ENV["SHOT"]) if ENV["SHOT"]
  end

  it "keeps the link for other files" do
    comment_with(file_fixture("attachment1.txt"), content_type: "text/plain")
    visit hcb_code_path(hcb_code)

    expect(page).to have_link("📎 attachment")
    expect(page).to have_no_css(".comment__image")
  end
end
