import { Controller } from '@hotwired/stimulus'
import { addLayer, removeLayer } from '../layers'

export default class extends Controller {
  static targets = [
    'sidebar',
    'overlay',
    'toggle',
    'scrollContainer',
    'dropdown',
  ]
  static values = { key: String }

  connect() {
    this.restoreState()
    this.handleResize = this.handleResize.bind(this)
    this.handleSidebarClick = this.handleSidebarClick.bind(this)
    window.addEventListener('resize', this.handleResize)
    this.handleResize()
    // Delegated, because the admin nav is rendered into a Turbo Frame after
    // this controller connects, so its items don't exist yet.
    this.sidebarTarget.addEventListener('click', this.handleSidebarClick)
  }

  disconnect() {
    cancelAnimationFrame(this.restoreScrollFrame)
    window.removeEventListener('resize', this.handleResize)
    this.sidebarTarget.removeEventListener('click', this.handleSidebarClick)
    removeLayer(this)
  }

  saveState() {
    sessionStorage.setItem(
      `sidebar:${this.keyValue}`,
      JSON.stringify({
        scrollTop: this.scrollContainerTarget.scrollTop,
        dropdowns: this.dropdownTargets
          .filter(dropdown => dropdown.open)
          .map(dropdown => dropdown.dataset.sidebarDropdownKey),
      })
    )
  }

  restoreState() {
    const state = JSON.parse(sessionStorage.getItem(`sidebar:${this.keyValue}`))
    if (!state) return

    // Keep the server's active section open, including on direct settings links.
    this.dropdownTargets.forEach(dropdown => {
      dropdown.open ||= state.dropdowns.includes(
        dropdown.dataset.sidebarDropdownKey
      )
    })
    this.restoreScrollFrame = requestAnimationFrame(() => {
      this.scrollContainerTarget.scrollTop = state.scrollTop
    })
  }

  handleSidebarClick(event) {
    const item = event.target.closest(
      '.dock__item:not(summary.dock__item,.user-menu-trigger)'
    )
    if (item && this.sidebarTarget.contains(item)) this.close()
  }

  handleResize() {
    const isDesktop = window.innerWidth >= 1024
    this.sidebarTarget.toggleAttribute('inert', !isDesktop)
    if (isDesktop) {
      this.sidebarTarget.removeAttribute('aria-hidden')
    } else {
      this.sidebarTarget.setAttribute('aria-hidden', 'true')
    }
    this.overlayTarget.classList.add('overlay--hidden')
    this.sidebarTarget.style.left = isDesktop ? '0' : ''
    if (isDesktop) {
      this.toggleTarget.setAttribute('aria-expanded', 'false')
      // Always shown on desktop, so there's nothing for Escape to close
      removeLayer(this)
    }
  }

  open() {
    this.sidebarTarget.style.left = '0'
    this.sidebarTarget.removeAttribute('inert')
    this.sidebarTarget.removeAttribute('aria-hidden')
    this.overlayTarget.classList.remove('overlay--hidden')
    this.toggleTarget.setAttribute('aria-expanded', 'true')
    addLayer(this, () => this.close())
  }

  close() {
    if (window.innerWidth < 1024) {
      this.sidebarTarget.style.left = `-${this.sidebarTarget.offsetWidth}px`
      this.sidebarTarget.setAttribute('inert', '')
      this.sidebarTarget.setAttribute('aria-hidden', 'true')
      this.overlayTarget.classList.add('overlay--hidden')
      this.toggleTarget.setAttribute('aria-expanded', 'false')
      removeLayer(this)
    }
  }
}
