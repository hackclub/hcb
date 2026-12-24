import { Controller } from '@hotwired/stimulus'
import { openModal } from '../../modal'

const DISMISSED_KEY = 'hcb:welcome-dismissed'

export default class extends Controller {
  static targets = ['dialog', 'error', 'welcome']

  welcomeTargetConnected(welcome) {
    welcome.querySelector('button').hidden = false
    try {
      welcome.hidden = sessionStorage.getItem(DISMISSED_KEY) === '1'
    } catch {
      // The banner still works when storage is disabled.
    }
  }

  dismissWelcome() {
    this.welcomeTarget.hidden = true
    try {
      sessionStorage.setItem(DISMISSED_KEY, '1')
    } catch {
      // Dismiss for this page only.
    }
  }

  connect() {
    if (
      this.dialogTarget.dataset.showOnLoad === 'true' ||
      location.hash === '#email'
    ) {
      openModal(this.dialogTarget)
    }
  }

  invalid(event) {
    const email = event.target
    if (email.type !== 'email') return

    event.preventDefault()
    email.setAttribute('aria-invalid', 'true')
    this.errorTarget.textContent = email.validity.valueMissing
      ? 'Enter your email address.'
      : 'Enter a valid email address, like you@example.com.'
    email.focus()
  }

  clearError(event) {
    event.target.removeAttribute('aria-invalid')
    this.errorTarget.textContent = ''
  }
}
