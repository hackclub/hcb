/*
  Limits an <input type="number"> to a specified number of decimal places.
*/

import { Controller } from '@hotwired/stimulus'

export default class extends Controller {
  static values = {
    places: { type: Number, default: 2 },
  }

  truncate(e) {
    const split = e.target.value.split('.')

    if (this.placesValue == 0 && split.length == 2) {
      e.target.value = split[0]
      e.target.dispatchEvent(new Event('input'))
    } else if (split.length == 2 && split[1].length > this.placesValue) {
      e.target.value = [split[0], split[1].slice(0, this.placesValue)].join('.')
      e.target.dispatchEvent(new Event('input'))
    }
  }

  // <input type="number"> rejects pasted text like "$1,234.50", so strip currency formatting first.
  paste(e) {
    const text = e.clipboardData?.getData('text') ?? ''
    const cleaned = text.replace(/[$,\s]/g, '')

    if (cleaned === text || !/^(\d+\.?\d*|\.\d+)$/.test(cleaned)) return

    e.preventDefault()
    e.target.value = cleaned
    e.target.dispatchEvent(new Event('input', { bubbles: true }))
    this.truncate(e)
  }

  pad(e) {
    e.target.value = parseFloat(e.target.value).toFixed(this.placesValue)
  }
}
