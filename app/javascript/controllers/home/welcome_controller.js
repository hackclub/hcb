import { Controller } from '@hotwired/stimulus'

const DISMISSED_KEY = 'hcb:welcome-dismissed'

export default class extends Controller {
  connect() {
    this.element.querySelector('button').hidden = false
    try {
      this.element.hidden = sessionStorage.getItem(DISMISSED_KEY) === '1'
    } catch {
      // The banner still works when storage is disabled.
    }
  }

  dismiss() {
    this.element.hidden = true
    try {
      sessionStorage.setItem(DISMISSED_KEY, '1')
    } catch {
      // Dismiss for this page only.
    }
  }
}
