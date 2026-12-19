import { Controller } from '@hotwired/stimulus'

import { USDollar } from '../common/money'

export default class extends Controller {
  static targets = ['checkbox', 'summary', 'review', 'list', 'template']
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

  toggleRow({ target, currentTarget }) {
    if (target.closest('a, button, input, label, select, textarea')) return

    currentTarget
      .querySelector('[data-transaction-selection-target="checkbox"]')
      .click()
  }

  // Reads the dataset rather than Stimulus params, which JSON-parse values and
  // would mangle a hashid like "12e345" or a memo like "1.50".
  toggle({ target }) {
    const {
      transactionSelectionIdParam: id,
      transactionSelectionMemoParam: memo,
      transactionSelectionDateParam: date,
      transactionSelectionAmountParam: amount,
      transactionSelectionMaxParam: max,
    } = target.dataset
    const transactions = this.transactionsValue.filter(
      transaction => transaction.id !== id
    )
    if (target.checked) transactions.push({ id, memo, date, amount, max })
    this.transactionsValue = transactions
    this.refresh()
  }

  remove({ currentTarget }) {
    const id = currentTarget.dataset.transactionSelectionIdParam
    const index = this.transactionsValue.findIndex(
      transaction => transaction.id === id
    )
    this.transactionsValue = this.transactionsValue.filter(
      transaction => transaction.id !== id
    )
    this.refresh()
    const buttons = this.listTarget.querySelectorAll('button')
    ;(
      buttons[Math.min(index, buttons.length - 1)] || this.summaryTarget
    ).focus()
  }

  setAmount({ target }) {
    const max = target.max
    if (this.cents(target.value) < 0) target.value = ''
    else if (max && this.cents(target.value) > this.cents(max))
      target.value = max
    this.updateAmount(target, target.value)
  }

  settleAmount({ target }) {
    const cents = this.cents(target.value)
    target.value = cents > 0 ? (cents / 100).toFixed(2) : target.max
    this.updateAmount(target, target.value)
  }

  updateAmount(input, amount) {
    const id = input.closest('li').dataset.transactionId
    this.transactionsValue = this.transactionsValue.map(transaction =>
      transaction.id === id ? { ...transaction, amount } : transaction
    )
    this.announce()
  }

  cents(value) {
    const cents = Math.round(Number(value) * 100)
    return Number.isFinite(cents) ? cents : 0
  }

  clear() {
    this.transactionsValue = []
    this.refresh()
  }

  refresh() {
    this.checkboxTargets.forEach(checkbox =>
      this.checkboxTargetConnected(checkbox)
    )
    const transactions = this.transactionsValue
    this.reviewTarget.hidden = transactions.length === 0
    this.listTarget.replaceChildren(
      ...transactions.map(transaction => {
        const row = this.templateTarget.content.cloneNode(true)
        row.querySelector('li').dataset.transactionId = transaction.id
        row.querySelector('[data-memo]').textContent = transaction.memo
        row.querySelector('[data-date]').textContent = transaction.date
        row.querySelector('[data-left]').textContent =
          `· up to ${USDollar.format(transaction.max)}`
        const amount = row.querySelector('[data-amount]')
        amount.value = transaction.amount
        amount.max = transaction.max
        amount.setAttribute(
          'aria-label',
          `Amount to repay on ${transaction.memo}, up to ${USDollar.format(transaction.max)}`
        )
        const remove = row.querySelector('button')
        remove.dataset.transactionSelectionIdParam = transaction.id
        remove.setAttribute('aria-label', `Remove ${transaction.memo}`)
        return row
      })
    )
    this.announce()
  }

  announce() {
    const transactions = this.transactionsValue
    const cents = transactions.reduce(
      (sum, transaction) => sum + this.cents(transaction.amount),
      0
    )
    this.summaryTarget.textContent = `${transactions.length} selected · ${USDollar.format(cents / 100)}`
    this.dispatch('change', { detail: transactions })
  }
}
