import { Controller } from '@hotwired/stimulus'
import { openModal } from '../modal'

// The "Other ways to give" modal on the donation page. Its tabs are the `tabs`
// controller's; this opens the modal, and on the right one.
export default class extends Controller {
  static targets = ['tablist']
  static values = { open: Boolean }

  // Tabs sit in a row on phones and a column from Tailwind's `sm` up
  column = matchMedia('(min-width: 640px)')

  // Opens itself for `?ways_to_give=true`, once. Not on connect, which runs
  // again when a modal moves (app/javascript/modal.js).
  initialize() {
    if (!this.openValue) return

    // So neither the page Back restores nor a refresh opens it again
    this.openValue = false
    const url = new URL(location.href)
    url.searchParams.delete('ways_to_give')
    history.replaceState(history.state, '', url)
    openModal(this.element)
  }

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
