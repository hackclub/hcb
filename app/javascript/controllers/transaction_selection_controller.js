import { Controller } from '@hotwired/stimulus'

import { USDollar } from '../common/money'

// The picked transactions in the repayment picker. They outlive the rows
// listing them, since the list is filtered and paginated, so each row's
// checkbox is checked from here as it connects.
export default class extends Controller {
  static targets = ['checkbox', 'summary', 'total', 'clear']
  // total: when set, what the amounts are filling up to, so a new pick starts
  // at what's still needed (up to what's left to repay on it).
  // max: the most that can be picked at once (0 for no limit).
  static values = { transactions: Array, total: String, max: Number }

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
  // would mangle a hashid like "12e345". The row's whole pick (see
  // DisbursementsHelper#repaid_transaction_data) is JSON in its own attribute.
  toggle({ target }) {
    const transaction = JSON.parse(
      target.dataset.transactionSelectionTransaction
    )
    const transactions = this.transactionsValue.filter(
      ({ id }) => id !== transaction.id
    )
    if (
      target.checked &&
      this.maxValue &&
      transactions.length >= this.maxValue
    ) {
      target.checked = false
      if (this.hasSummaryTarget)
        this.summaryTarget.textContent = `You can repay up to ${this.maxValue} expenses at a time.`
      return
    }
    if (target.checked)
      transactions.push({
        ...transaction,
        amount: this.defaultAmount(
          transactions,
          transaction.amount,
          transaction.max
        ),
      })
    this.transactionsValue = transactions
    this.refresh()
  }

  defaultAmount(others, amount, max) {
    if (!this.totalValue) return amount

    const needed =
      this.cents(this.totalValue) -
      others.reduce(
        (sum, transaction) => sum + this.cents(transaction.amount),
        0
      )
    if (needed <= 0) return amount
    return (Math.min(needed, this.cents(max)) / 100).toFixed(2)
  }

  // A click anywhere on a row toggles its checkbox, like the ledger's rows
  // open their transaction. The checkbox's own label handles itself.
  toggleRow(event) {
    if (event.target.closest('label, a, button, input')) return
    event.currentTarget
      .querySelector('[data-transaction-selection-target="checkbox"]')
      ?.click()
  }

  // From the transfer form or split editor, when a transaction is edited or removed there.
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
      (sum, transaction) => sum + this.cents(transaction.amount),
      0
    )
    const count = transactions.length
    if (this.hasTotalTarget)
      this.totalTarget.textContent = count ? USDollar.format(cents / 100) : ''
    if (this.hasSummaryTarget)
      this.summaryTarget.textContent = count
        ? `${count} expense${count === 1 ? '' : 's'}`
        : 'Nothing picked yet'
    if (this.hasClearTarget) this.clearTarget.hidden = count === 0
    if (announce) this.dispatch('change', { detail: transactions })
  }

  cents(value) {
    return Math.round(Number(value) * 100) || 0
  }
}
