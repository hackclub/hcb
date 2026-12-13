import { Controller } from '@hotwired/stimulus'

const COOKIE = 'admin_sidebar_collapsed'
const DESKTOP = '(min-width: 1024px)'
// How long the pointer has to rest on the window's left edge before the
// sidebar peeks, so sweeping past it (to the browser's back button, another
// window, a table's first column) doesn't throw the sidebar over the page.
const PEEK_DELAY = 350
// Grace period before a peeked sidebar hides, so overshooting its edge
// doesn't snap it shut.
const UNPEEK_DELAY = 300

// Lets admins collapse the sidebar on desktop. The layout renders the
// collapsed state from a cookie so pages load without a flash; while
// collapsed, resting the pointer on the left edge of the window peeks the
// sidebar over the page until the pointer leaves it. Mobile keeps the sidebar controller's
// drawer, and these classes only take effect at desktop widths.
export default class extends Controller {
  static targets = ['sidebar', 'collapseButton', 'expandButton']
  static classes = ['collapsed', 'peek', 'instant']

  initialize() {
    this.track = this.track.bind(this)
    this.unpeek = this.unpeek.bind(this)
    this.focusLeft = this.focusLeft.bind(this)
  }

  connect() {
    // Turbo can restore a cached page from before the sidebar was toggled on
    // another page, or with it mid-peek and no listeners left to close it.
    this.element.classList.remove(this.peekClass)
    const collapsed = document.cookie.split('; ').includes(`${COOKIE}=1`)
    if (collapsed !== this.collapsed) {
      // Snap into place rather than animating from the cached state.
      this.element.classList.add(this.instantClass)
      this.element.classList.toggle(this.collapsedClass, collapsed)
      requestAnimationFrame(() =>
        requestAnimationFrame(() =>
          this.element.classList.remove(this.instantClass)
        )
      )
    }
    this.syncLabel()
  }

  disconnect() {
    this.cancelPeek()
    this.stopTracking()
  }

  toggle() {
    this.collapsed ? this.expand() : this.collapse()
  }

  // ` toggles the sidebar, unless it's being typed somewhere.
  shortcut(event) {
    if (event.key !== '`' || event.repeat) return
    if (event.metaKey || event.ctrlKey || event.altKey) return
    if (!window.matchMedia(DESKTOP).matches) return
    const target = event.target
    // The sidebar's search is focused on load, so let ` through from it
    // while it's empty.
    const emptySearch =
      target.matches?.('[data-admin-nav-search-target~="input"]') &&
      !target.value
    if (
      !emptySearch &&
      target.closest?.('input, textarea, select, [contenteditable]')
    )
      return
    if (target.isContentEditable) return
    // Leave open modals and popovers alone
    if (document.querySelector('dialog[open]')) return
    event.preventDefault()
    if (this.collapsed) {
      this.expand({ focus: false })
    } else {
      // Focus inside would be lost once the sidebar hides.
      this.collapse({
        focus: this.sidebarTarget.contains(document.activeElement),
      })
    }
  }

  collapse({ focus = true } = {}) {
    this.element.classList.add(this.collapsedClass)
    this.hide()
    this.persist(true)
    this.syncLabel()
    if (focus) this.expandButtonTarget.focus()
  }

  expand({ focus = true } = {}) {
    this.element.classList.remove(this.collapsedClass)
    this.hide()
    this.persist(false)
    this.syncLabel()
    if (focus) this.collapseButtonTarget.focus()
  }

  peekSoon(event) {
    // A held button means a drag or text selection is passing through.
    if (event.buttons) return
    this.cancelPeek()
    this.peekTimer = setTimeout(() => this.peek(), PEEK_DELAY)
  }

  cancelPeek() {
    clearTimeout(this.peekTimer)
  }

  peek() {
    if (!this.collapsed || !window.matchMedia(DESKTOP).matches) return
    this.cancelUnpeek()
    if (this.element.classList.contains(this.peekClass)) return
    this.element.classList.add(this.peekClass)
    // The sidebar slides in under a pointer that may not move again before
    // leaving, so it can't rely on its own mouseenter/mouseleave; follow the
    // pointer across the page instead.
    document.addEventListener('mousemove', this.track)
    document.documentElement.addEventListener('mouseleave', this.unpeek)
    this.sidebarTarget.addEventListener('focusout', this.focusLeft)
  }

  // Escape closes a peeked sidebar, handing focus back to the expand button
  // if it was inside.
  dismiss() {
    if (!this.element.classList.contains(this.peekClass)) return
    if (document.querySelector('dialog[open]')) return
    this.hide()
  }

  // Tabbing out of a peeked sidebar closes it.
  focusLeft(event) {
    const next = event.relatedTarget
    if (next && !this.sidebarTarget.contains(next)) this.hide()
  }

  // Peeks the collapsed sidebar for its search shortcut.
  reveal() {
    this.peek()
  }

  track(event) {
    // Measure against where the sidebar ends up, not where it is mid-slide.
    const inside =
      this.sidebarTarget.contains(event.target) ||
      event.clientX <= this.sidebarTarget.offsetWidth
    inside ? this.cancelUnpeek() : this.unpeek()
  }

  cancelUnpeek() {
    clearTimeout(this.unpeekTimer)
    this.unpeekTimer = null
  }

  unpeek() {
    // Stay out while something is typed into it (e.g. its search), or while a
    // keyboard user is working inside it.
    if (this.typingInside || this.keyboardInside) return
    if (this.unpeekTimer) return
    this.unpeekTimer = setTimeout(() => this.hide(), UNPEEK_DELAY)
  }

  hide() {
    const peeked = this.element.classList.contains(this.peekClass)
    const focusInside = this.sidebarTarget.contains(document.activeElement)
    this.element.classList.remove(this.peekClass)
    this.stopTracking()
    // Focus would otherwise be stranded in the now-hidden sidebar.
    if (peeked && focusInside && this.collapsed) this.expandButtonTarget.focus()
  }

  stopTracking() {
    this.cancelUnpeek()
    document.removeEventListener('mousemove', this.track)
    document.documentElement.removeEventListener('mouseleave', this.unpeek)
    this.sidebarTarget.removeEventListener('focusout', this.focusLeft)
  }

  // While collapsed the button only shows on a peek, where it pins the sidebar.
  syncLabel() {
    this.collapseButtonTarget.setAttribute(
      'aria-label',
      this.collapsed ? 'Keep sidebar open' : 'Hide sidebar'
    )
    for (const button of [this.collapseButtonTarget, this.expandButtonTarget]) {
      button.setAttribute('aria-expanded', !this.collapsed)
    }
  }

  get typingInside() {
    const focused = document.activeElement
    return (
      this.sidebarTarget.contains(focused) &&
      !!focused.closest('input, textarea, select, [contenteditable]')
    )
  }

  get keyboardInside() {
    return !!this.sidebarTarget.querySelector(':focus-visible')
  }

  get collapsed() {
    return this.element.classList.contains(this.collapsedClass)
  }

  persist(collapsed) {
    document.cookie = collapsed
      ? `${COOKIE}=1; path=/; max-age=31536000; samesite=lax`
      : `${COOKIE}=; path=/; max-age=0; samesite=lax`
  }
}
