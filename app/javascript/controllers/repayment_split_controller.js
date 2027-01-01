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
    'limit',
  ]
  // max: the most expenses one transfer can repay, which the server enforces.
  static values = { total: String, max: { type: Number, default: 15 } }

  initialize() {
    this.transactions = []
  }

  // Opening and closing the modal moves it in the page, which reconnects this
  // controller, so the picks are kept on it and drawn again here.
  connect() {
    this.renderList()
    this.updateForm()
  }

  selectionChanged({ detail: transactions }) {
    if (transactions.length > this.maxValue) {
      // The newest pick is last; unchecks it.
      transactions = transactions.slice(0, this.maxValue)
      this.dispatch('set', { detail: transactions })
    }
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
        memo.title = transaction.memo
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
    this.updateAmount(target, { typing: true })
  }

  // Once done: a blank or zero amount is kept, with an error asking for an
  // amount (see validateRow), rather than quietly becoming everything left.
  settleAmount({ target }) {
    const cents = this.cents(target.value)
    if (cents > 0) target.value = (cents / 100).toFixed(2)
    this.updateAmount(target)
  }

  updateAmount(input, { typing = false } = {}) {
    const { id } = input.dataset
    this.transactions = this.transactions.map(transaction =>
      transaction.id === id
        ? { ...transaction, amount: input.value }
        : transaction
    )
    const transaction = this.transactions.find(t => t.id === id)
    if (transaction)
      this.validateRow(input.closest('tr'), transaction, { typing })
    this.updateForm()
    this.dispatch('set', { detail: this.transactions })
  }

  remove({ currentTarget }) {
    const { id } = currentTarget.dataset
    const index = this.transactions.findIndex(t => t.id === id)
    this.transactions = this.transactions.filter(t => t.id !== id)
    this.renderList()
    this.updateForm()
    this.dispatch('set', { detail: this.transactions })

    // Keep focus in the list, or on the way back in once it's empty.
    const buttons = this.listTarget.querySelectorAll('button')
    ;(
      buttons[Math.min(index, buttons.length - 1)] ||
      this.element.querySelector(
        '[data-transaction-selection-target="checkbox"], input[type="search"]'
      )
    )?.focus()
  }

  validateRow(row, transaction, { typing = false } = {}) {
    const input = row.querySelector('[data-amount]')
    const error = row.querySelector('[data-amount-error]')
    const amount = this.cents(transaction.amount)
    const max = this.cents(transaction.max)
    // A blank or zero amount is only an error once typing is done.
    let message = ''
    if (amount > max)
      message = `Can't exceed ${this.format(max)} left to repay.`
    else if (!typing && amount <= 0)
      message = 'Enter an amount, or remove this expense.'
    input.setCustomValidity(message)
    error.textContent = message
    error.hidden = !message
    error.id ||= `repayment_split_amount_error_${transaction.id}`
    input.setAttribute('aria-invalid', Boolean(message))
    if (message) input.setAttribute('aria-describedby', error.id)
    else input.removeAttribute('aria-describedby')
  }

  updateForm() {
    const transactions = this.transactions
    this.inputsTarget.replaceChildren(
      ...transactions.map(transaction => {
        const input = document.createElement('input')
        input.type = 'hidden'
        input.name = `repaid_amounts[${transaction.id}]`
        input.value = (this.cents(transaction.amount) / 100).toFixed(2)
        return input
      })
    )

    const total = this.cents(this.totalValue)
    const picked = transactions.reduce(
      (sum, transaction) => sum + this.cents(transaction.amount),
      0
    )
    const hasBlankAmount = transactions.some(
      transaction => this.cents(transaction.amount) <= 0
    )
    const hasInvalidAmount =
      hasBlankAmount ||
      transactions.some(
        transaction =>
          this.cents(transaction.amount) > this.cents(transaction.max)
      )
    const ready =
      transactions.length > 0 &&
      !hasInvalidAmount &&
      picked > 0 &&
      picked <= total
    this.submitTarget.disabled = !ready
    this.limitTarget.hidden = transactions.length < this.maxValue

    const count = transactions.length
    const remainder = total - picked
    if (!count) {
      this.statusTarget.textContent = `Pick expenses totaling up to ${this.format(total)}.`
    } else if (hasBlankAmount) {
      this.statusTarget.textContent =
        'Enter an amount for each expense, or remove it.'
    } else if (hasInvalidAmount) {
      this.statusTarget.textContent =
        "Enter an amount up to what's left to repay on each expense."
    } else if (picked > total) {
      this.statusTarget.textContent = `${this.format(picked - total)} too much. Lower an amount to continue.`
    } else if (remainder > 0) {
      this.statusTarget.textContent = `${this.format(picked)} of ${this.format(total)} picked · the other ${this.format(remainder)} stays a regular transfer`
    } else if (count > 1) {
      this.statusTarget.textContent = `${this.format(total)} across ${count} expenses`
    } else if (picked === this.cents(transactions[0].max)) {
      this.statusTarget.textContent = `Repays ${transactions[0].memo} in full`
    } else {
      this.statusTarget.textContent = `Puts all ${this.format(total)} toward ${transactions[0].memo}`
    }

    if (!ready) {
      delete this.formTarget.dataset.turboConfirm
    } else if (count === 1 && remainder === 0) {
      this.formTarget.dataset.turboConfirm = `Mark this transfer as repaying "${transactions[0].memo}"? Both sides of the transfer will take that expense's category, and it won't count as income or spending. This can't be undone.`
    } else {
      const expenses = `${count} expense${count === 1 ? '' : 's'}`
      const repayments = `${count} repayment${count === 1 ? '' : 's'}`
      const marking =
        remainder > 0
          ? `${this.format(picked)} of this transfer`
          : 'this transfer'
      const rest =
        remainder > 0 ? ` and a ${this.format(remainder)} transfer` : ''
      this.formTarget.dataset.turboConfirm = `Mark ${marking} as repaying ${expenses}? Balances won't change. To record it, HCB reverses the original ${this.format(total)} transfer and re-sends it as ${repayments}${rest}. Both organizations will see these as new transactions. This can't be undone.`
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
