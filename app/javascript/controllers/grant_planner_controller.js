import { Controller } from '@hotwired/stimulus'
import { formatCents, parseGrantCents } from '../common/grant_amount'

export default class extends Controller {
  static targets = ['amount', 'total', 'error']

  connect() {
    for (const input of this.amountTargets) input.readOnly = false
    this.calculate()
  }

  calculate() {
    let total = 0
    let invalid = false
    for (const input of this.amountTargets) {
      const cents = parseGrantCents(input.value.trim() || '0')
      input.setAttribute('aria-invalid', String(cents === null))
      if (cents === null) invalid = true
      else total += cents
    }
    this.errorTarget.hidden = !invalid
    this.totalTarget.value = invalid ? '–' : formatCents(total)
  }

  format({ target }) {
    const cents = parseGrantCents(target.value)
    if (cents !== null) target.value = formatCents(cents)
  }
}
