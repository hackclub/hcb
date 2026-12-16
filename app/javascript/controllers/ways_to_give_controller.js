import { Controller } from '@hotwired/stimulus'
import { openModal } from '../modal'

// The tabs in the "Other ways to give" modal on the donation page.
export default class extends Controller {
  static targets = ['tablist', 'tab', 'panel']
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

  // `modal:open` carries the button that opened it (app/javascript/modal.js)
  open({ detail }) {
    this.show(detail?.trigger?.dataset.way)
  }

  select({ currentTarget }) {
    this.show(currentTarget.dataset.way)
  }

  // Either pair of arrows, whichever way the tabs are laid out
  move(event) {
    const tabs = this.tabTargets
    const from = tabs.indexOf(event.currentTarget)
    const to = {
      ArrowDown: from + 1,
      ArrowRight: from + 1,
      ArrowUp: from - 1,
      ArrowLeft: from - 1,
      Home: 0,
      End: -1,
    }[event.key]
    if (to === undefined) return

    event.preventDefault()
    const next = tabs.at(to % tabs.length)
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
    // `invisible`, not `hidden`: the panels share a grid cell, so the modal
    // stays as tall as the tallest one
    this.panelTargets.forEach(panel => {
      panel.classList.toggle('invisible', panel.dataset.way !== way)
    })
  }
}
