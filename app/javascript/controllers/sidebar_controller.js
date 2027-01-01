import { Controller } from '@hotwired/stimulus'
import { DESKTOP } from '../breakpoints'
import { addLayer, removeLayer } from '../layers'

export default class extends Controller {
  static targets = ['sidebar', 'overlay', 'toggle']

  initialize() {
    this.desktop = window.matchMedia(DESKTOP)
    this.close = this.close.bind(this)
    this.handleSidebarClick = this.handleSidebarClick.bind(this)
  }

  connect() {
    // Mobile browser controls resize the viewport without leaving drawer mode.
    this.desktop.addEventListener('change', this.close)
    this.close()
    // Delegated, because the admin nav is rendered into a Turbo Frame after
    // this controller connects, so its items don't exist yet.
    this.sidebarTarget.addEventListener('click', this.handleSidebarClick)
  }

  disconnect() {
    this.desktop.removeEventListener('change', this.close)
    this.sidebarTarget.removeEventListener('click', this.handleSidebarClick)
    removeLayer(this)
  }

  handleSidebarClick(event) {
    const item = event.target.closest(
      '.dock__item:not(summary.dock__item,.user-menu-trigger)'
    )
    if (item && this.sidebarTarget.contains(item)) this.close()
  }

  open() {
    this.sidebarTarget.style.left = '0'
    this.sidebarTarget.removeAttribute('inert')
    this.sidebarTarget.removeAttribute('aria-hidden')
    this.overlayTarget.classList.remove('overlay--hidden')
    this.toggleTarget.setAttribute('aria-expanded', 'true')
    addLayer(this, this.close)
  }

  close() {
    this.sidebarTarget.style.left = ''
    this.sidebarTarget.toggleAttribute('inert', !this.desktop.matches)
    if (this.desktop.matches) this.sidebarTarget.removeAttribute('aria-hidden')
    else this.sidebarTarget.setAttribute('aria-hidden', 'true')
    this.overlayTarget.classList.add('overlay--hidden')
    this.toggleTarget.setAttribute('aria-expanded', 'false')
    removeLayer(this)
  }
}
