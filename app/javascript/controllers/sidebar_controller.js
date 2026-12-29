import { Controller } from '@hotwired/stimulus'
import { DESKTOP } from '../breakpoints'
import { addLayer, removeLayer } from '../layers'

export default class extends Controller {
  static targets = ['sidebar', 'overlay', 'toggle']

  connect() {
    this.handleResize = this.handleResize.bind(this)
    this.handleSidebarClick = this.handleSidebarClick.bind(this)
    // Changes to the mobile browser chrome shouldn't dismiss the drawer.
    this.desktop = window.matchMedia(DESKTOP)
    this.desktop.addEventListener('change', this.handleResize)
    this.handleResize()
    // Delegated, because the admin nav is rendered into a Turbo Frame after
    // this controller connects, so its items don't exist yet.
    this.sidebarTarget.addEventListener('click', this.handleSidebarClick)
  }

  disconnect() {
    this.desktop.removeEventListener('change', this.handleResize)
    this.sidebarTarget.removeEventListener('click', this.handleSidebarClick)
    removeLayer(this)
  }

  handleSidebarClick(event) {
    const item = event.target.closest(
      '.dock__item:not(summary.dock__item,.user-menu-trigger)'
    )
    if (item && this.sidebarTarget.contains(item)) this.close()
  }

  handleResize() {
    const isDesktop = this.desktop.matches
    this.sidebarTarget.toggleAttribute('inert', !isDesktop)
    if (isDesktop) {
      this.sidebarTarget.removeAttribute('aria-hidden')
    } else {
      this.sidebarTarget.setAttribute('aria-hidden', 'true')
      // Menus are rendered in the body, so hiding the sidebar won't hide them.
      if (
        this.sidebarTarget.querySelector(
          '[data-menu-target~="toggle"][aria-expanded="true"]'
        )
      ) {
        document.dispatchEvent(new CustomEvent('hcb:close-menus'))
      }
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
    if (!this.desktop.matches) {
      this.sidebarTarget.style.left = `-${this.sidebarTarget.offsetWidth}px`
      this.sidebarTarget.setAttribute('inert', '')
      this.sidebarTarget.setAttribute('aria-hidden', 'true')
      this.overlayTarget.classList.add('overlay--hidden')
      this.toggleTarget.setAttribute('aria-expanded', 'false')
      removeLayer(this)
    }
  }
}
