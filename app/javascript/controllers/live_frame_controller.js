import { Controller } from '@hotwired/stimulus'

// Reloads a turbo frame every so often while someone is looking at it.
export default class extends Controller {
  static values = { seconds: { type: Number, default: 60 } }

  connect() {
    this.loadedAt = null
    this.element.addEventListener('turbo:frame-load', this.loaded)
    this.element.addEventListener('turbo:frame-missing', this.missing)
    document.addEventListener('visibilitychange', this.refresh)
    this.timer = setInterval(this.refresh, 5000)
  }

  disconnect() {
    clearInterval(this.timer)
    this.element.removeEventListener('turbo:frame-load', this.loaded)
    this.element.removeEventListener('turbo:frame-missing', this.missing)
    document.removeEventListener('visibilitychange', this.refresh)
  }

  loaded = () => {
    this.loadedAt = Date.now()
  }

  // HCB broke, or they were signed out. Turbo would replace what's there with
  // "Content missing". Keeping it is more use, and it says when it's from.
  missing = event => {
    event.preventDefault()
    if (event.detail.response.redirected) return window.location.reload()

    if (!this.loadedAt) {
      this.element.textContent = "This didn't load. HCB will keep trying."
    }
    this.loadedAt = Date.now()
  }

  refresh = () => {
    // Until it has loaded once, the frame's own lazy loading is in charge.
    if (!this.loadedAt || document.hidden || this.beingRead) return
    if (Date.now() - this.loadedAt < this.secondsValue * 1000) return

    this.loadedAt = Date.now()
    this.element.reload()
  }

  // Swapping the contents would close what they opened, or lose their place.
  get beingRead() {
    return (
      this.element.querySelector('details[open]') !== null ||
      [...this.element.querySelectorAll('.overflow-auto')].some(
        scroller => scroller.scrollTop > 0
      )
    )
  }
}
