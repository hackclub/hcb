import { Controller } from '@hotwired/stimulus'
import showConfirm from '../confirm'

export default class extends Controller {
  static values = {
    message: { type: String, default: 'Are you sure?' },
    title: { type: String, default: 'Are you sure?' },
    confirmText: { type: String, default: 'Confirm' },
  }

  // For a link, which is only followed once it's confirmed.
  async follow(event) {
    const link = event.currentTarget
    const newTab = event.metaKey || event.ctrlKey || link.target === '_blank'
    event.preventDefault()

    const confirmed = await showConfirm(this.messageValue, {
      title: this.titleValue,
      confirmText: this.confirmTextValue,
    })
    if (!confirmed) return

    if (newTab) window.open(link.href, '_blank', 'noopener')
    else window.location.assign(link.href)
  }

  async request(event) {
    if (
      event.type === 'change' &&
      event.target.type === 'checkbox' &&
      event.target.checked
    )
      return

    if (event.type === 'click') event.preventDefault()

    const confirmed = await showConfirm(this.messageValue, {
      title: this.titleValue,
      confirmText: this.confirmTextValue,
    })

    if (!confirmed) {
      if (event.type === 'change' && event.target.type === 'checkbox') {
        event.target.checked = true
        event.target.dispatchEvent(new Event('change', { bubbles: true }))
      }
      return
    }

    if (event.type === 'click') {
      const checkbox = this.element.querySelector('input[type="checkbox"]')
      if (checkbox) checkbox.checked = true
    }

    this.element.closest('form')?.requestSubmit()
  }
}
