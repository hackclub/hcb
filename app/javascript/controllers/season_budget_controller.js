import { Controller } from '@hotwired/stimulus'
import { formatCents, parseGrantCents } from '../common/grant_amount'

export default class extends Controller {
  static targets = ['expense', 'goal', 'error', 'subtotal', 'fee']
  static values = { fee: Number }

  connect() {
    for (const field of this.expenseTargets) field.readOnly = false
    this.calculate()
  }

  reset() {
    for (const field of this.expenseTargets) field.value = field.defaultValue
    this.calculate()
  }

  calculate() {
    const expenses = this.expenseTargets.map(field => {
      const cents = parseGrantCents(field.value.trim() || '0')
      field.setAttribute('aria-invalid', String(cents === null))
      return cents
    })
    const invalid = expenses.includes(null)
    this.errorTarget.hidden = !invalid
    const subtotal = expenses.reduce((sum, cents) => sum + cents, 0)
    // The fee is a percentage of incoming funds, not of the expenses.
    const goal = Math.round((subtotal * 100) / (100 - this.feeValue))
    this.subtotalTarget.textContent = invalid ? '–' : formatCents(subtotal)
    this.feeTarget.textContent = invalid ? '–' : formatCents(goal - subtotal)
    this.goalTarget.value = invalid ? '–' : formatCents(goal)
  }

  format({ target }) {
    const cents = parseGrantCents(target.value.trim() || '0')
    if (cents !== null) target.value = formatCents(cents)
  }
}
