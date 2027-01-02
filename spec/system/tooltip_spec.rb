# frozen_string_literal: true

require "rails_helper"

# Shared tooltips (app/assets/javascripts/ui.js)
RSpec.describe "Tooltips", type: :system do
  let_it_be(:user) { create(:user) }

  before { sign_in(user) }

  # A real touch, which fires touchstart and then click, unlike Capybara's mouse click
  def tap(selector)
    x, y = find(selector).evaluate_script("(({ x, y, width, height }) => [x + width / 2, y + height / 2])(this.getBoundingClientRect())")
    browser_page = page.driver.browser.page
    browser_page.command("Input.dispatchTouchEvent", type: "touchStart", touchPoints: [{ x:, y: }])
    browser_page.command("Input.dispatchTouchEvent", type: "touchEnd", touchPoints: [])
  end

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

  it "opens tooltips on tap for non-interactive info icons and clamps them inside a 320px viewport" do
    page.driver.resize(320, 740)
    page.driver.browser.page.command("Emulation.setTouchEmulationEnabled", enabled: true, maxTouchPoints: 1)
    visit my_reimbursements_path
    expect(page).to have_text("No reports found!")

    execute_script(<<~JS)
      document.body.insertAdjacentHTML(
        'beforeend',
        '<a id="info-tip" class="tooltipped tooltipped--w" aria-label="Per IRS guidelines, for a contribution to be tax-deductible, no goods or services may be provided." style="position:fixed;top:120px;left:12px;">i</a>'
      )
    JS

    tap("#info-tip")
    expect(page).to have_css("#tooltip-container.active", text: "Per IRS guidelines")

    rect = find("#tooltip-container").evaluate_script("this.getBoundingClientRect().toJSON()")
    expect(rect["left"]).to be >= 0
    expect(rect["right"]).to be <= 320

    # Tapping again closes the tooltip
    tap("#info-tip")
    expect(page).to have_no_css("#tooltip-container.active")
  end

  it "closes when a frame replaces its icon, but stays open and next to its icon when another frame loads", :aggregate_failures do
    visit my_reimbursements_path
    expect(page).to have_text("No reports found!")

    other_frame, own_frame = evaluate_async_script(<<~JS)
      const [done] = arguments
      const container = document.getElementById('tooltip-container')
      const frame = document.getElementById('my_reimbursements_mine')
      const openTooltip = position => {
        frame.insertAdjacentHTML(position, '<a class="tooltipped tooltipped--s tooltipped--tappable" aria-label="More info">i</a>')
        const icon = position === 'afterend' ? frame.nextElementSibling : frame.lastElementChild
        icon.click()
        return icon
      }
      ;(async () => {
        await frame.loaded
        frame.insertAdjacentHTML('afterbegin', '<div style="height: 90px"></div>')
        const icon = openTooltip('afterend')
        await frame.reload()
        await Promise.all(container.getAnimations().map(animation => animation.finished))
        const gap = container.getBoundingClientRect().top - icon.getBoundingClientRect().bottom
        const otherFrame = [container.className, Math.round(gap)]

        openTooltip('beforeend')
        const opened = container.className
        await frame.reload()
        done([otherFrame, [opened, container.className]])
      })()
    JS

    expect(other_frame).to eq(["active", 5])
    expect(own_frame).to eq(["active", ""])
  end

  # Hover opens it on a wide window; on a narrow one, the click's own focus does
  [1280, 320].each do |width|
    it "keeps the tooltip open when its icon is clicked with a mouse in a #{width}px window" do
      page.driver.resize(width, 740)
      visit my_reimbursements_path
      expect(page).to have_text("No reports found!")

      execute_script(<<~JS)
        document.body.insertAdjacentHTML(
          'beforeend',
          '<a id="info-tip" tabindex="0" class="tooltipped tooltipped--s" aria-label="More info" style="position:fixed;z-index:9999;top:120px;left:150px;">i</a>'
        )
        // Runs after the tooltip's own click listener on the document
        window.addEventListener('click', () => {
          window.tooltipAfterClick = document.getElementById('tooltip-container').className
        })
      JS

      find("#info-tip").click
      expect(evaluate_script("window.tooltipAfterClick")).to eq("active")
    end
  end
end
