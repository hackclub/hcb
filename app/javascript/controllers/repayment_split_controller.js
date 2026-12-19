import { Controller } from '@hotwired/stimulus'

import { USDollar } from '../common/money'

// "Mark as a repayment" on a transfer from another organization. Turns the
// picked expenses (from transaction-selection) into the form's fields, and
// only lets it go once their amounts add up to the transfer. One expense is
// linked to the transfer; several redo it as a repayment of each, which the
// confirmation spells out.
export default class extends Controller {
  static targets = ['form', 'inputs', 'status', 'submit']
  static values = { total: String, sender: String }

  selectionChanged({ detail: transactions }) {
    this.inputsTarget.replaceChildren(
      ...transactions.map(transaction => {
        const input = document.createElement('input')
        input.type = 'hidden'
        input.name = `repaid_amounts[${transaction.id}]`
        input.value = transaction.amount
        return input
      })
    )

    const total = this.cents(this.totalValue)
    const picked = transactions.reduce(
      (sum, transaction) => sum + this.cents(transaction.amount),
      0
    )
    const ready = transactions.length > 0 && picked === total
    this.submitTarget.disabled = !ready

    if (!transactions.length) {
      this.statusTarget.textContent = `Pick expenses adding up to ${this.format(total)}.`
    } else if (picked !== total) {
      const difference = this.format(Math.abs(total - picked))
      this.statusTarget.textContent = `${this.format(picked)} of ${this.format(total)} · ${difference} ${picked < total ? 'to go' : 'too much'}`
    } else {
      this.statusTarget.textContent = ''
    }

    const split = transactions.length > 1
    this.submitTarget.textContent = split
      ? `Split into ${transactions.length} repayments`
      : 'Mark as a repayment'
    this.formTarget.dataset.turboConfirm = split
      ? `This sends ${this.format(total)} back to ${this.senderValue} to undo the transfer, then ${transactions.length} repayment transfers from ${this.senderValue}, one for each expense, each taking that expense's category. HCB reviews them together, and neither organization's balance changes overall.`
      : `Mark this transfer as repaying "${transactions[0]?.memo}"? Both sides of the transfer will take that expense's category, and it won't count as income or spending. This can't be undone.`
  }

  cents(value) {
    const cents = Math.round(Number(value) * 100)
    return Number.isFinite(cents) ? cents : 0
  }

  format(cents) {
    return USDollar.format(cents / 100)
  }
}
