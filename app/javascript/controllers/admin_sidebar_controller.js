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
  static classes = ['collapsed', 'peek']

  initialize() {
    this.track = this.track.bind(this)
    this.unpeek = this.unpeek.bind(this)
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
    if (target.closest?.('input, textarea, select, [contenteditable]')) return
    if (target.isContentEditable) return
    // Leave open modals and popovers alone
    if (document.querySelector('dialog[open]')) return
    event.preventDefault()
    this.collapsed
      ? this.expand({ focus: false })
      : this.collapse({ focus: false })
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
  }

  // Peeks the collapsed sidebar for its search shortcut.
  reveal() {
    this.peek()
  }

  track(event) {
    // Measure against where the sidebar ends up, not where it is mid-slide.
    // Focus inside (e.g. typing in its search) also keeps it out.
    const inside =
      this.sidebarTarget.contains(event.target) ||
      this.sidebarTarget.contains(document.activeElement) ||
      event.clientX <= this.sidebarTarget.offsetWidth
    inside ? this.cancelUnpeek() : this.unpeek()
  }

  cancelUnpeek() {
    clearTimeout(this.unpeekTimer)
    this.unpeekTimer = null
  }

  unpeek() {
    if (this.unpeekTimer) return
    this.unpeekTimer = setTimeout(() => this.hide(), UNPEEK_DELAY)
  }

  hide() {
    this.element.classList.remove(this.peekClass)
    this.stopTracking()
  }

  stopTracking() {
    this.cancelUnpeek()
    document.removeEventListener('mousemove', this.track)
    document.documentElement.removeEventListener('mouseleave', this.unpeek)
  }

  // While collapsed the button only shows on a peek, where it pins the sidebar.
  syncLabel() {
    this.collapseButtonTarget.setAttribute(
      'aria-label',
      this.collapsed ? 'Keep sidebar open' : 'Hide sidebar'
    )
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
