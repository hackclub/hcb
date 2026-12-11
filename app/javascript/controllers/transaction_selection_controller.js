import { Controller } from '@hotwired/stimulus'

import { USDollar } from '../common/money'

// The picked transactions in the repayment picker. They outlive the rows
// listing them, since the list is filtered and paginated, so each row's
// checkbox is checked from here as it connects.
export default class extends Controller {
  static targets = ['checkbox', 'summary', 'total', 'clear']
  static values = { transactions: Array }

  connect() {
    this.refresh()
  }

  checkboxTargetConnected(checkbox) {
    checkbox.checked = this.transactionsValue.some(
      transaction =>
        transaction.id === checkbox.dataset.transactionSelectionIdParam
    )
  }

  // Reads the dataset rather than Stimulus params, which JSON-parse values and
  // would mangle a hashid like "12e345" or a memo like "1.50".
  toggle({ target }) {
    const {
      transactionSelectionIdParam: id,
      transactionSelectionMemoParam: memo,
      transactionSelectionDateParam: date,
      transactionSelectionAmountParam: amount,
    } = target.dataset
    const transactions = this.transactionsValue.filter(
      transaction => transaction.id !== id
    )
    if (target.checked) transactions.push({ id, memo, date, amount })
    this.transactionsValue = transactions
    this.refresh()
  }

  // From the transfer form, when a transaction is removed there.
  set({ detail }) {
    this.transactionsValue = detail
    this.refresh({ announce: false })
  }

  clear() {
    this.transactionsValue = []
    this.refresh()
  }

  refresh({ announce = true } = {}) {
    this.checkboxTargets.forEach(checkbox =>
      this.checkboxTargetConnected(checkbox)
    )
    const transactions = this.transactionsValue
    const cents = transactions.reduce(
      (sum, transaction) => sum + Math.round(Number(transaction.amount) * 100),
      0
    )
    const count = transactions.length
    this.totalTarget.textContent = count ? USDollar.format(cents / 100) : ''
    this.summaryTarget.textContent = count
      ? `${count} expense${count === 1 ? '' : 's'}`
      : 'Nothing picked yet'
    this.clearTarget.hidden = count === 0
    if (announce) this.dispatch('change', { detail: transactions })
  }
}
