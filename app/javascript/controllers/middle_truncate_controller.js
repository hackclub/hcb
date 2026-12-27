import { Controller } from '@hotwired/stimulus'

export default class extends Controller {
  static values = { text: String, tail: { type: Number, default: 4 } }

  connect() {
    this.observer = new ResizeObserver(() => this.fit())
    this.observer.observe(this.element.parentElement)
    this.refit = this.refit.bind(this)
    this.element.addEventListener('turbo:morph-element', this.refit)
    // The observer's first callback does the initial fit
    this.element.style.textOverflow = 'clip'
    if (document.fonts && document.fonts.status !== 'loaded') {
      document.fonts.ready.then(() => this.fit())
    }
  }

  disconnect() {
    this.observer?.disconnect()
    this.element.removeEventListener('turbo:morph-element', this.refit)
  }

  refit() {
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
