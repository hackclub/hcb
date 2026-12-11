import { Controller } from '@hotwired/stimulus'

// Shortens text that doesn't fit on one line by cutting out the middle, so the
// end stays readable: "belltower-linkedin-2.png" -> "belltow…in-2.png". Keeps
// the extension plus a few characters before it, then fits as much of the
// start as the element's width allows. The element should be one line with
// `overflow: hidden`, and able to shrink (`min-width: 0` in a flex row).
export default class extends Controller {
  static values = { text: String, tail: { type: Number, default: 4 } }

  connect() {
    // Watch the parent: the element's own width changes as its text does
    this.observer = new ResizeObserver(() => this.fit())
    this.observer.observe(this.element.parentElement)
    // A Turbo morph (page refresh) puts the full text and the CSS ellipsis
    // back without reconnecting this controller
    this.refit = this.refit.bind(this)
    this.element.addEventListener('turbo:morph-element', this.refit)
    this.refit()
    // Widths change once the web font loads
    document.fonts?.ready.then(() => this.fit())
  }

  disconnect() {
    this.observer?.disconnect()
    this.element.removeEventListener('turbo:morph-element', this.refit)
  }

  refit() {
    // The CSS ellipsis is only a fallback for before this runs; left on, it
    // adds a second "…" whenever the fit is off by a subpixel
    this.element.style.textOverflow = 'clip'
    this.fit()
  }

  fit() {
    const text = this.textValue
    const el = this.element
    const fits = () => el.scrollWidth <= el.clientWidth
    el.textContent = text
    if (fits()) return

    const extension = text.match(/\.[^.\s]{1,6}$/)?.[0] ?? ''
    const tailLength = Math.min(extension.length + this.tailValue, text.length)
    const tail = text.slice(-tailLength)
    const head = text.slice(0, -tailLength)

    // Longest start that still fits
    let low = 0
    let high = head.length
    while (low < high) {
      const mid = Math.ceil((low + high) / 2)
      el.textContent = `${head.slice(0, mid).trimEnd()}…${tail}`
      if (fits()) low = mid
      else high = mid - 1
    }
    el.textContent = `${head.slice(0, low).trimEnd()}…${tail}`
  }
}
