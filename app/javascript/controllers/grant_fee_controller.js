import { Controller } from '@hotwired/stimulus'
import { formatCents, parseGrantCents } from '../common/grant_amount'

export default class extends Controller {
  static targets = ['example', 'calculator', 'amount', 'error', 'fee', 'net']

  connect() {
    this.calculate()
    this.calculatorTarget.hidden = false
    this.exampleTarget.hidden = true
  }

  get cents() {
    return parseGrantCents(this.amountTarget.value)
  }

  calculate() {
    const cents = this.cents
    const empty = this.amountTarget.value.trim() === ''
    const invalid = cents === null && !empty
    this.amountTarget.setAttribute('aria-invalid', String(invalid))
    this.errorTarget.hidden = !invalid
    if (cents === null) {
      this.feeTarget.textContent = '–'
      this.netTarget.textContent = '–'
      return
    }

    // Match Event#total_fees_v2_cents, which rounds accumulated fees upward.
    const fee = Math.ceil((cents * 7) / 100)
    this.feeTarget.textContent = formatCents(fee)
    this.netTarget.textContent = formatCents(cents - fee)
  }

  format() {
    const cents = this.cents
    if (cents === null) return

    this.amountTarget.value = formatCents(cents).slice(1)
  }
}
