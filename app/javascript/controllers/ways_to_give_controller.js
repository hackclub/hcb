import { Controller } from '@hotwired/stimulus'

// The "Other ways to give" modal on the donation page: a tab per way to give,
// starting on the one whose button opened the modal.
export default class extends Controller {
  static targets = ['tab', 'panel']

  // `modal:open` carries the button that opened it (app/javascript/modal.js)
  open({ detail }) {
    this.show(detail?.trigger?.dataset.way)
  }

  select({ currentTarget }) {
    this.show(currentTarget.dataset.way)
  }

  // Arrow keys move between tabs, which sit in a row on phones and a column otherwise
  move(event) {
    const step = { ArrowDown: 1, ArrowRight: 1, ArrowUp: -1, ArrowLeft: -1 }[
      event.key
    ]
    if (!step) return

    event.preventDefault()
    const tabs = this.tabTargets
    const next =
      tabs[
        (tabs.indexOf(event.currentTarget) + step + tabs.length) % tabs.length
      ]
    this.show(next.dataset.way)
    next.focus()
  }

  show(way) {
    if (!this.tabTargets.some(tab => tab.dataset.way === way)) return

    this.tabTargets.forEach(tab => {
      const selected = tab.dataset.way === way
      tab.setAttribute('aria-selected', selected)
      tab.tabIndex = selected ? 0 : -1
    })
    this.panelTargets.forEach(panel => {
      panel.hidden = panel.dataset.way !== way
    })
  }
}
