# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Pasting an image into a comment", type: :system do
  let_it_be(:user) { create(:user, phone_number: "+18556254225") }
  let_it_be(:event) { create(:event, :with_positive_balance) }
  let(:hcb_code) { event.canonical_transactions.sole.local_hcb_code }

  # A 1x1 PNG
  let(:png_base64) { "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==" }

  def paste(text: nil, image: true)
    execute_script(<<~JS, png_base64, text, image)
      const [base64, text, image] = arguments
      const data = new DataTransfer()
      if (image) {
        const bytes = Uint8Array.from(atob(base64), c => c.charCodeAt(0))
        data.items.add(new File([bytes], 'image.png', { type: 'image/png' }))
      }
      if (text) data.setData('text/plain', text)
      const textarea = document.getElementById('comment_textarea')
      textarea.focus()
      textarea.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }))
    JS
  end

  before_all do
    create(:organizer_position_invite, :accepted, event:, user:)
  end

  before do
    sign_in(user)
    visit hcb_code_path(hcb_code)
  end

  it "attaches the image to the comment" do
    paste
    expect(page).to have_css("[data-file-upload-target=preview].active", text: "image.png")

    fill_in "comment_textarea", with: "Here's the screenshot"
    click_on "Add comment"

    expect(page).to have_css(".comment__image img[alt='image.png']")
    comment = hcb_code.reload.ledger_item.comments.sole
    expect(comment.content).to eq("Here's the screenshot")
    expect(comment.file.filename.to_s).to eq("image.png")
  end

  it "pastes text when the clipboard also has text" do
    paste(text: "a\tb")
    expect(page).to have_no_css("[data-file-upload-target=preview].active")
  end
end
