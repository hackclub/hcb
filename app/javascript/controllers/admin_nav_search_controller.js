import { Controller } from '@hotwired/stimulus'
import { isDesktop } from '../breakpoints'

// Filters the admin sidebar's links as you type. Matching sections open, and
// sections, groups and links with no match hide. A query that matches a
// section's name keeps all of that section's links. Enter follows the first
// visible link (with an empty query it does nothing) and Escape clears the
// query. Shift+/ (?) focuses the field from anywhere on the page except
// another text field.
//
// The nav itself loads lazily into a turbo frame, so the filter re-runs
// whenever that frame finishes loading.
export default class extends Controller {
  static targets = ['input', 'nav', 'empty']
  static values = { autofocus: Boolean }

  // On desktop, the admin homepage loads with the search field focused so you
  // can start typing straight away. Skipped when the sidebar is collapsed (focusing
  // would have to peek it), when the page has its own autofocus field, or
  // when something else already has focus.
  connect() {
    if (!this.autofocusValue) return
    if (!window.matchMedia('(min-width: 1024px)').matches) return
    if (this.element.closest('.admin-app--sidebar-collapsed')) return
    if (document.querySelector('[autofocus]')) return
    if (document.querySelector('dialog[open]')) return
    const focused = document.activeElement
    if (focused && focused !== document.body) return

    this.inputTarget.focus({ preventScroll: true })
  }

  filter() {
    const query = this.query
    const links = this.navTarget.querySelectorAll('a.dock__item')

    this.navTarget.querySelectorAll('details.dock').forEach(section => {
      if (!section.hasAttribute('data-was-open')) {
        section.dataset.wasOpen = section.open
      }

      const sectionMatches = matches(
        label(section.querySelector('summary')),
        query
      )
      let visibleLinks = 0

      section.querySelectorAll(':scope > a.dock__item').forEach(link => {
        link.hidden = !(sectionMatches || matches(label(link), query))
        if (!link.hidden) visibleLinks++
      })

      section.hidden = query && visibleLinks == 0
      section.open = query
        ? visibleLinks > 0
        : section.dataset.wasOpen == 'true'
      if (!query) delete section.dataset.wasOpen
    })

    // Links outside a section (e.g. Resources) match on their own label.
    links.forEach(link => {
      if (link.closest('details.dock')) return
      link.hidden = !matches(label(link), query)
    })

    // A group heading hides when nothing between it and the next heading is
    // still showing.
    this.navTarget
      .querySelectorAll('[data-nav-group-header]')
      .forEach(header => {
        let sibling = header.nextElementSibling
        let anyVisible = false
        while (sibling && !sibling.hasAttribute('data-nav-group-header')) {
          if (!sibling.hidden) anyVisible = true
          sibling = sibling.nextElementSibling
        }
        header.hidden = !anyVisible
      })

    this.emptyTarget.hidden = !query || this.firstVisibleLink != null
  }

  keydown(event) {
    if (event.key == 'Enter') {
      event.preventDefault()
      if (this.query) this.firstVisibleLink?.click()
    } else if (event.key == 'Escape' && this.inputTarget.value) {
      event.preventDefault()
      this.inputTarget.value = ''
      this.filter()
    }
  }

  focusShortcut(event) {
    if (event.key !== '?' || event.repeat) return
    if (event.metaKey || event.ctrlKey || event.altKey) return
    const target = event.target
    if (target.closest?.('input, textarea, select, [contenteditable]')) return
    if (target.isContentEditable) return
    // Leave open modals alone
    if (document.querySelector('dialog[open]')) return
    // Below desktop widths the sidebar is a drawer that's usually closed.
    if (!isDesktop()) return

    event.preventDefault()
    // Lets a collapsed sidebar peek open so the field can take focus.
    this.dispatch('reveal')
    this.inputTarget.focus()
    this.inputTarget.select()
  }

  // Re-apply the query once the lazily loaded nav arrives.
  navLoaded() {
    if (this.query) this.filter()
  }

  get query() {
    return this.inputTarget.value.trim().toLowerCase()
  }

  get firstVisibleLink() {
    return (
      [...this.navTarget.querySelectorAll('a.dock__item')].find(
        link => !link.hidden && !link.closest('[hidden]')
      ) || null
    )
  }
}

// The label span, so badge counts don't match a query.
function label(element) {
  return element?.querySelector('.dock__item-label')?.textContent || ''
}

function matches(text, query) {
  return !query || text.toLowerCase().includes(query)
}
