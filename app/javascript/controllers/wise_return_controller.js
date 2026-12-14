import { Controller } from '@hotwired/stimulus'

// When a Wise transfer is picked in the return-mapping combobox, prefills its
// failure reason (unless the admin typed their own) and adds any
// duplicate-refund warning to the submit confirmation.
export default class extends Controller {
  static targets = ['input', 'submit']

  connect() {
    this.baseConfirm = this.submitTarget.dataset.turboConfirm
  }

  pick({ detail: { option } }) {
    this.fillReason(option)
    this.updateConfirm(option)
  }

  fillReason(option) {
    const input = this.inputTarget
    const untouched = input.value === '' || input.value === this.lastFilled

    if (!untouched) return

    const reason = option?.return_reason ?? ''
    input.value = reason
    this.lastFilled = reason
  }

  updateConfirm(option) {
    const warning = option?.duplicate_refund_warning
    this.submitTarget.dataset.turboConfirm = warning
      ? `${this.baseConfirm}\n\n${warning}`
      : this.baseConfirm
  }
}
