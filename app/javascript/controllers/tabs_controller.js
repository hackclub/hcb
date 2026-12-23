// app/javascript/controllers/tabs_controller.js
import { Controller } from '@hotwired/stimulus'

const panelOf = btn => btn.getAttribute('aria-controls') ?? btn.id

// Connects to data-controller="tabs"
export default class extends Controller {
  static targets = ['btn', 'tab']
  static values = { defaultTab: String }
  static classes = ['hidden']

  connect() {
    this.tabTargets.forEach(tab => this.toggle(tab, false)) // hide all tabs by default
    this.show(this.defaultTabValue) // OPEN DEFAULT TAB
  }

  defaultTabValueChanged() {
    this.show(this.defaultTabValue)
  }

  select(event) {
    this.show(panelOf(event.currentTarget))
  }

  move(event) {
    const btns = this.btnTargets
    const from = btns.indexOf(event.currentTarget)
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
    const next = btns.at(to % btns.length)
    this.show(panelOf(next))
    next.focus()
  }

  show(id) {
    // Only the first match: some menus render two panels with the same id.
    const active = this.tabTargets.find(tab => tab.id === id)
    if (!active) return

    this.tabTargets.forEach(tab => this.toggle(tab, tab === active))
    this.btnTargets.forEach(btn => {
      const selected = panelOf(btn) === id
      btn.classList.toggle('active', selected)
      if (btn.getAttribute('role') !== 'tab') return

      btn.setAttribute('aria-selected', selected)
      btn.tabIndex = selected ? 0 : -1
    })
  }

  toggle(tab, shown) {
    if (this.hasHiddenClass) tab.classList.toggle(this.hiddenClass, !shown)
    else tab.hidden = !shown
  }
}
