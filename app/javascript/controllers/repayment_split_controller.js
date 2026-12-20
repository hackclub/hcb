import { Controller } from '@hotwired/stimulus'

import { USDollar } from '../common/money'

// "Mark as a repayment" on a transfer from another organization. Renders the
// picked expenses (from transaction-selection) with editable repayment amounts,
// turns them into the form's fields, and lets it submit for any total up to
// the transfer. One expense for the full transfer links in place; multiple
// expenses or a partial amount undo the transfer and send repayments (plus any
// remaining internal transfer) right away.
export default class extends Controller {
  static targets = [
    'form',
    'inputs',
    'status',
    'submit',
    'selectedSection',
    'list',
    'template',
  ]
  static values = { total: String, sender: String }

  connect() {
    this.transactions = []
  }

  selectionChanged({ detail: transactions }) {
    this.transactions = transactions
    this.renderList()
    this.updateForm()
  }

  renderList() {
    this.selectedSectionTarget.hidden = this.transactions.length === 0
    this.listTarget.replaceChildren(
      ...this.transactions.map(transaction => {
        const row = this.templateTarget.content.cloneNode(true)
        const tr = row.querySelector('tr')
        tr.classList.toggle('muted', Boolean(transaction.pending))
        const memo = row.querySelector('[data-memo]')
        memo.textContent = transaction.memo
        row.querySelector('[data-date]').textContent = transaction.date
        const input = row.querySelector('[data-amount]')
        input.value = transaction.amount
        input.max = transaction.max
        input.dataset.id = transaction.id
        input.setAttribute(
          'aria-label',
          `Amount to repay on ${transaction.memo}, up to ${this.format(this.cents(transaction.max))}`
        )
        row.querySelector('[data-max]').textContent =
          `of ${this.format(this.cents(transaction.max))} left`
        this.validateRow(tr, transaction)
        const remove = row.querySelector('button')
        remove.dataset.id = transaction.id
        remove.setAttribute('aria-label', `Remove ${transaction.memo}`)
        return row
      })
    )
  }

  setAmount({ target }) {
    if (this.cents(target.value) < 0) target.value = ''
    this.updateAmount(target)
  }

  settleAmount({ target }) {
    const cents = this.cents(target.value)
    target.value = cents > 0 ? (cents / 100).toFixed(2) : target.max
    this.updateAmount(target)
  }

  updateAmount(input) {
    const { id } = input.dataset
    this.transactions = this.transactions.map(transaction =>
      transaction.id === id
        ? { ...transaction, amount: input.value }
        : transaction
    )
    const transaction = this.transactions.find(t => t.id === id)
    if (transaction) this.validateRow(input.closest('tr'), transaction)
    this.updateForm()
    this.dispatch('set', { detail: this.transactions })
  }

  remove({ currentTarget }) {
    const { id } = currentTarget.dataset
    this.transactions = this.transactions.filter(t => t.id !== id)
    this.renderList()
    this.updateForm()
    this.dispatch('set', { detail: this.transactions })
  }

  validateRow(row, transaction) {
    const input = row.querySelector('[data-amount]')
    const error = row.querySelector('[data-amount-error]')
    const amount = this.cents(transaction.amount)
    const max = this.cents(transaction.max)
    let message = ''
    if (amount > max) {
      message = `Can't exceed ${this.format(max)} left to repay.`
    }
    input.setCustomValidity(message)
    error.textContent = message
    error.hidden = !message
    input.setAttribute('aria-invalid', Boolean(message))
  }

  updateForm() {
    const transactions = this.transactions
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
    const hasInvalidAmount = transactions.some(transaction => {
      const amount = this.cents(transaction.amount)
      return amount <= 0 || amount > this.cents(transaction.max)
    })
    const ready =
      transactions.length > 0 &&
      !hasInvalidAmount &&
      picked > 0 &&
      picked <= total
    this.submitTarget.disabled = !ready

    const remainder = total - picked
    if (!transactions.length) {
      this.statusTarget.textContent = `Pick expenses totaling up to ${this.format(total)}.`
    } else if (hasInvalidAmount) {
      this.statusTarget.textContent =
        "Enter an amount up to what's left to repay on each expense."
    } else if (picked > total) {
      this.statusTarget.textContent = `${this.format(picked)} of ${this.format(total)} · ${this.format(picked - total)} over the transfer`
    } else if (remainder > 0) {
      this.statusTarget.textContent = `${this.format(picked)} of ${this.format(total)} · ${this.format(remainder)} stays an internal transfer`
    } else if (transactions.length === 1) {
      this.statusTarget.textContent = `${this.format(total)} · Links directly to this transfer`
    } else {
      this.statusTarget.textContent = `${this.format(total)} across ${transactions.length} expenses`
    }

    const split = transactions.length > 1 || remainder > 0
    if (!split) {
      this.submitTarget.textContent = 'Mark as a repayment'
      this.formTarget.dataset.turboConfirm = `Mark this transfer as repaying "${transactions[0]?.memo}"? Both sides of the transfer will take that expense's category, and it won't count as income or spending. This can't be undone.`
    } else if (remainder > 0) {
      this.submitTarget.textContent =
        transactions.length === 1
          ? 'Split transfer'
          : `Split into ${transactions.length} repayments`
      const repaymentCopy =
        transactions.length === 1
          ? `a ${this.format(picked)} repayment transfer for "${transactions[0]?.memo}"`
          : `${transactions.length} repayment transfers totaling ${this.format(picked)}`
      this.formTarget.dataset.turboConfirm = `This immediately sends ${this.format(total)} back to ${this.senderValue} to undo the transfer, then sends ${repaymentCopy} and a ${this.format(remainder)} internal transfer for the rest. Neither organization's balance changes overall, and this can't be undone.`
    } else {
      this.submitTarget.textContent = `Split into ${transactions.length} repayments`
      this.formTarget.dataset.turboConfirm = `This immediately sends ${this.format(total)} back to ${this.senderValue} to undo the transfer, then sends ${transactions.length} repayment transfers from ${this.senderValue}, one for each expense, each taking that expense's category. Neither organization's balance changes overall, and this can't be undone.`
    }
  }

  cents(value) {
    const cents = Math.round(Number(value) * 100)
    return Number.isFinite(cents) ? cents : 0
  }

  format(cents) {
    return USDollar.format(cents / 100)
  }
}
