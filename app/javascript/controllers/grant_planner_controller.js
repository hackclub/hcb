import { Controller } from '@hotwired/stimulus'
import { formatCents, parseGrantCents } from '../common/grant_amount'

export default class extends Controller {
  static targets = ['amount', 'total', 'error', 'share']

  connect() {
    for (const input of this.amountTargets) input.readOnly = false
    this.calculate()
  }

  calculate() {
    const amounts = this.amountTargets.map(input => {
      const cents = parseGrantCents(input.value.trim() || '0')
      input.setAttribute('aria-invalid', String(cents === null))
      return cents
    })
    const invalid = amounts.includes(null)
    const total = invalid ? 0 : amounts.reduce((sum, cents) => sum + cents, 0)
    this.shareTargets.forEach((bar, index) => {
      const percent = total ? (amounts[index] / total) * 100 : 0
      bar.style.setProperty('--share', `${percent}%`)
    })
    this.errorTarget.hidden = !invalid
    this.totalTarget.value = invalid ? '–' : formatCents(total)
  }

  format({ target }) {
    const cents = parseGrantCents(target.value)
    if (cents !== null) target.value = formatCents(cents)
  }
}
