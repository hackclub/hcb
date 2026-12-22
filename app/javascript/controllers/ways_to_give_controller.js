import { Controller } from '@hotwired/stimulus'

// The "Other ways to give" modal on the donation page. Its tabs are the `tabs`
// controller's; this opens it on the tab of the button that was pressed.
export default class extends Controller {
  static targets = ['tablist']

  // Tabs sit in a row on phones and a column from Tailwind's `sm` up
  column = matchMedia('(min-width: 640px)')

  connect() {
    this.orient()
    this.column.addEventListener('change', this.orient)
  }

  disconnect() {
    this.column.removeEventListener('change', this.orient)
  }

  orient = () => {
    this.tablistTarget.setAttribute(
      'aria-orientation',
      this.column.matches ? 'vertical' : 'horizontal'
    )
  }

  // `modal:open` carries the button that opened it (app/javascript/modal.js),
  // which names the panel to open on
  open({ detail }) {
    const panel = detail?.trigger?.dataset.panel
    if (panel) this.element.dataset.tabsDefaultTabValue = panel
  }
}
