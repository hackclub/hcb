import { Controller } from '@hotwired/stimulus'

const COOKIE = 'admin_sidebar_collapsed'
const DESKTOP = '(min-width: 1024px)'
// Grace period before a peeked sidebar hides, so brushing past its edge
// (or crossing into a menu it opened) doesn't flicker it shut.
const UNPEEK_DELAY = 200

// Lets admins collapse the sidebar on desktop. The layout renders the
// collapsed state from a cookie so pages load without a flash; while
// collapsed, hovering the left edge of the window peeks the sidebar over the
// page until the pointer leaves it. Mobile keeps the sidebar controller's
// drawer, and these classes only take effect at desktop widths.
export default class extends Controller {
  static targets = ['sidebar', 'collapseButton', 'expandButton']
  static classes = ['collapsed', 'peek']

  initialize() {
    this.track = this.track.bind(this)
    this.unpeek = this.unpeek.bind(this)
  }

  disconnect() {
    this.stopTracking()
  }

  toggle() {
    this.collapsed ? this.expand() : this.collapse()
  }

  collapse() {
    this.element.classList.add(this.collapsedClass)
    this.hide()
    this.persist(true)
    this.expandButtonTarget.focus()
  }

  expand() {
    this.element.classList.remove(this.collapsedClass)
    this.hide()
    this.persist(false)
    this.collapseButtonTarget.focus()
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

  get collapsed() {
    return this.element.classList.contains(this.collapsedClass)
  }

  persist(collapsed) {
    document.cookie = collapsed
      ? `${COOKIE}=1; path=/; max-age=31536000; samesite=lax`
      : `${COOKIE}=; path=/; max-age=0; samesite=lax`
  }
}
