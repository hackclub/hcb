import { Controller } from '@hotwired/stimulus'

// Submits a six-digit code as soon as it's complete.
export default class extends Controller {
  static targets = ['input', 'submit']

  input() {
    const digits = this.inputTarget.value.replace(/\D/g, '')

    if (
      digits.length === 6 &&
      digits !== this.submitted &&
      !this.submitTarget.disabled
    ) {
      this.element.requestSubmit(this.submitTarget)
    }
    this.submitted = digits
  }
}
