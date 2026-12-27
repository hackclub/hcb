# frozen_string_literal: true

require "rails_helper"

# Shared tooltips (app/assets/javascripts/ui.js)
RSpec.describe "Tooltips", type: :system do
  let_it_be(:user) { create(:user) }

  before { sign_in(user) }

  it "opens a tappable tooltip on keyboard focus, keeps its line breaks, and closes on Escape" do
    visit my_reimbursements_path
    expect(page).to have_text("No reports found!")

    # Focus and read back in one script, so nothing else on the page can move focus in between.
    opened, closed = evaluate_script(<<~JS)
      (() => {
        document.body.insertAdjacentHTML('beforeend', '<div id="tip" tabindex="0" class="tooltipped tooltipped--s tooltipped--tappable tooltipped--multiline">Pending</div>')
        const tip = document.getElementById('tip')
        tip.setAttribute('aria-label', 'Drafts: $5.00\\nWith HCB: $1.00')
        const container = document.getElementById('tooltip-container')
        tip.focus()
        const opened = [container.className, container.textContent]
        document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))
        return [opened, container.className]
      })()
    JS

    expect(opened).to eq(["active whitespace-pre-wrap", "Drafts: $5.00\nWith HCB: $1.00"])
    expect(closed).to eq("")
  end
end
