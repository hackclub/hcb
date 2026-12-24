import { Controller } from '@hotwired/stimulus'

import { USDollar } from '../common/money'

// Drives the transfer form, which asks what kind of transfer it is first and
// then shows that type's questions: a repayment picks the recipient's
// transactions and takes its name and total from them, while a transfer asks
// for them directly.
export default class extends Controller {
  static targets = [
    'types',
    'panel',
    'repaymentRadio',
    'repaymentHint',
    'repaymentName',
    'repaymentAmount',
    'repaidInputs',
    'repaidCard',
    'pickHint',
    'pickButton',
    'repaidFilled',
    'repaidList',
    'repaidTemplate',
    'repaidSplit',
    'repaidAmount',
    'repaidError',
    'fee',
  ]
  static values = { transactions: Array }
  static outlets = ['repayment-picker']

  connect() {
    // A name the server filled in from the picked transaction still follows
    // the pick; one passed in from elsewhere is kept.
    if (
      this.transactionsValue.length &&
      this.repaymentNameTarget.value ===
        this.repaymentName(this.transactionsValue)
    )
      this.autofilledName = this.repaymentNameTarget.value
    this.setRepaid(this.transactionsValue)
    this.select()
  }

  get type() {
    return this.element.querySelector(
      'input[name="disbursement[transfer_type]"]:checked'
    )?.value
  }

  select() {
    // Disabling the inactive panels keeps their fields out of validation and
    // out of the submitted params, since the panels share field names.
    for (const panel of this.panelTargets) {
      const active = panel.dataset.type === (this.type || '')
      panel.hidden = !active
      panel.disabled = !active
    }

    // Repayments never charge a fee, so admins don't get the option.
    if (this.hasFeeTarget) {
      const repayment = this.type === 'repayment'
      this.feeTarget.hidden = repayment
      for (const input of this.feeTarget.querySelectorAll('input'))
        input.disabled = repayment
    }
  }

  repaymentPicked({ detail }) {
    this.setRepaid(detail)
  }

  setRepaid(transactions) {
    this.transactionsValue = transactions
    this.updateRepaidTotals()
    this.repaidListTarget.replaceChildren(
      ...transactions.map(transaction => {
        const row = this.repaidTemplateTarget.content.cloneNode(true)
        const tr = row.querySelector('tr')
        tr.classList.toggle('muted', Boolean(transaction.pending))
        // Rendered by the server (DisbursementsHelper#repaid_transaction_data)
        const icon = row.querySelector('[data-icon]')
        icon.innerHTML = transaction.icon || ''
        icon.setAttribute('aria-label', transaction.type || '')
        row.querySelector('[data-status]').innerHTML = transaction.status || ''
        const memo = row.querySelector('[data-memo]')
        memo.textContent = transaction.memo
        memo.title = transaction.memo
        row.querySelector('[data-date]').textContent = transaction.date
        const amount = row.querySelector('[data-amount]')
        amount.value = transaction.amount
        amount.max = transaction.max
        amount.dataset.id = transaction.id
        this.paintRepayment(row.querySelector('tr'), transaction)
        const remove = row.querySelector('button')
        remove.dataset.id = transaction.id
        remove.setAttribute('aria-label', `Remove ${transaction.memo}`)
        return row
      })
    )
    // Every field is as wide as the largest amount left, so the fields and
    // the "of" after them line up, and none has to grow while typing (an
    // amount can't go over what's left).
    const width = Math.max(
      0,
      ...transactions.map(transaction => this.amountWidth(transaction.max))
    )
    this.repaidListTarget
      .querySelectorAll('[data-amount]')
      .forEach(input =>
        input.style.setProperty('width', `${width}ch`, 'important')
      )
    if (transactions.length) this.repaidErrorTarget.hidden = true

    this.fillName(transactions)
  }

  // Everything that follows the amounts: the submitted fields and the total.
  // Separate from setRepaid, so typing an amount doesn't redraw its own field.
  updateRepaidTotals() {
    const transactions = this.transactionsValue
    this.repaidInputsTarget.replaceChildren(
      ...transactions.flatMap(transaction => [
        this.hiddenInput(
          'disbursement[repaid_ledger_item_ids][]',
          transaction.id
        ),
        this.hiddenInput(
          `disbursement[repaid_amounts][${transaction.id}]`,
          (this.cents(transaction.amount) / 100).toFixed(2)
        ),
      ])
    )
    const selected = transactions.length > 0
    const cents = transactions.reduce(
      (sum, transaction) => sum + this.cents(transaction.amount),
      0
    )
    this.repaymentAmountTarget.value = selected ? (cents / 100).toFixed(2) : ''

    this.pickButtonTarget.hidden = selected
    this.repaidFilledTarget.hidden = !selected
    this.repaidAmountTarget.textContent = USDollar.format(cents / 100)
    // Each expense is repaid by its own transfer, so it takes that category.
    const count = transactions.length
    // Only worth saying when it's more than one transfer.
    this.repaidSplitTarget.textContent =
      count > 1 ? `Sent as ${count} transfers` : ''
    this.repaidSplitTarget.hidden = count <= 1
  }

  // While typing: kept between nothing and everything left to repay.
  // An amount over what's left is kept, with an error saying why (see
  // repaidAmountError), so it's fixed rather than quietly changed.
  setRepaidAmount({ target }) {
    if (this.cents(target.value) < 0) target.value = ''
    this.updateRepaidAmount(target, { typing: true })
  }

  // Once done: a blank or zero amount is kept, with an error asking for an
  // amount (see paintRepayment), rather than quietly becoming everything left.
  settleRepaidAmount({ target }) {
    const cents = this.cents(target.value)
    if (cents > 0) target.value = (cents / 100).toFixed(2)
    this.updateRepaidAmount(target)
  }

  updateRepaidAmount(input, { typing = false } = {}) {
    const { id } = input.dataset
    this.transactionsValue = this.transactionsValue.map(transaction =>
      transaction.id === id
        ? { ...transaction, amount: input.value }
        : transaction
    )
    this.paintRepayment(
      input.closest('tr'),
      this.transactionsValue.find(transaction => transaction.id === id),
      { typing }
    )
    this.updateRepaidTotals()
    this.fillName(this.transactionsValue)
    if (this.hasRepaymentPickerOutlet)
      this.repaymentPickerOutlet.setSelection(this.transactionsValue)
  }

  // Fills in the bar in the row under an expense's: what's been paid back,
  // what this transfer repays, and what would still be left, with a legend
  // of the amounts. Also spells
  // that out in the field's label, since the bar is hidden from screen readers.
  paintRepayment(row, transaction, { typing = false } = {}) {
    // Picks from before `total` existed have only what's left.
    const total = this.cents(transaction.total ?? transaction.max)
    const left = this.cents(transaction.max)
    const repaid = total - left
    // Mid-typing, the field can be blank or over what's left.
    const now = Math.min(Math.max(this.cents(transaction.amount), 0), left)
    const parts = { repaid, now, left: left - now }
    const format = cents => USDollar.format(cents / 100)

    const bar = row.nextElementSibling
    for (const [name, cents] of Object.entries(parts)) {
      const legend = bar.querySelector(`[data-legend="${name}"]`)
      legend.hidden = cents <= 0
      legend.querySelector('[data-amount-label]').textContent = format(cents)
    }

    // Widths as a share of the whole expense; a part worth anything is at
    // least a sliver. The repaying part starts 2px after the paid part, so
    // there's a gap between them.
    const share = cents => (total ? (cents * 100) / total : 0)
    const width = (cents, gap = 0) =>
      cents > 0 ? `max(3px, calc(${share(cents)}% - ${gap}px))` : '0px'
    bar.querySelector('[data-bar="repaid"]').style.width = width(repaid)
    const nowBar = bar.querySelector('[data-bar="now"]')
    nowBar.style.left = repaid > 0 ? `calc(${share(repaid)}% + 2px)` : '0px'
    nowBar.style.width = width(now, repaid > 0 ? 2 : 0)

    const input = row.querySelector('[data-amount]')
    const error = bar.querySelector('[data-amount-error]')
    // A blank or zero amount is only an error once typing is done.
    let message = ''
    if (this.cents(transaction.amount) > left)
      message = this.repaidAmountError(total, repaid, left)
    else if (!typing && this.cents(transaction.amount) <= 0)
      message = 'Enter an amount, or remove this expense.'
    input.setCustomValidity(message)
    error.textContent = message
    error.hidden = !message
    error.id ||= `repaid_amount_error_${transaction.id}`
    input.setAttribute('aria-invalid', Boolean(message))
    if (message) input.setAttribute('aria-describedby', error.id)
    else input.removeAttribute('aria-describedby')

    const said = [`Amount to repay on ${transaction.memo}`]
    said.push(`up to ${format(left)}`)
    if (repaid > 0)
      said.push(`${format(repaid)} of ${format(total)} already repaid`)
    input.setAttribute('aria-label', said.join(', '))
  }

  // "You can repay up to $315.13, since $84.87 of this $400.00 expense was
  // already repaid."
  repaidAmountError(total, repaid, left) {
    const format = cents => USDollar.format(cents / 100)
    if (repaid <= 0)
      return `You can repay up to ${format(left)}, the full expense.`
    return `You can repay up to ${format(left)}, since ${format(repaid)} of this ${format(total)} expense was already repaid.`
  }

  // How wide a field showing `value` is: a digit is 1ch (tabular figures) and
  // the point about a third of that. Set inline as important, since the
  // form's input styles fix their width.
  amountWidth(value) {
    const [whole] = Number(value).toFixed(2).split('.')
    return Math.min(Math.max(whole.length, 1), 7) + 2.4
  }

  cents(value) {
    const cents = Math.round(Number(value) * 100)
    return Number.isFinite(cents) ? cents : 0
  }

  removeRepaid({ currentTarget }) {
    const { id } = currentTarget.dataset
    const index = this.transactionsValue.findIndex(t => t.id === id)
    const transactions = this.transactionsValue.filter(t => t.id !== id)
    this.setRepaid(transactions)
    if (this.hasRepaymentPickerOutlet)
      this.repaymentPickerOutlet.setSelection(transactions)

    // Keep focus in the list, or on the way back in once it's empty.
    const buttons = this.repaidListTarget.querySelectorAll('button')
    ;(
      buttons[Math.min(index, buttons.length - 1)] || this.pickButtonTarget
    ).focus()
  }

  hiddenInput(name, value) {
    const input = document.createElement('input')
    input.type = 'hidden'
    input.name = name
    input.value = value
    return input
  }

  // Names the transfer after what it repays, unless a name was passed in.
  fillName(transactions) {
    const name = this.repaymentNameTarget.value
    if (name && name !== this.autofilledName) return

    this.autofilledName = transactions.length
      ? this.repaymentName(transactions)
      : ''
    this.repaymentNameTarget.value = this.autofilledName
  }

  // Matches the server's default name.
  repaymentName(transactions) {
    if (transactions.length === 1) {
      const name = `Repaying ${transactions[0].memo}`
      return name.length > 60 ? `${name.slice(0, 57)}...` : name
    }
    return `Repaying ${transactions.length} expenses`
  }

  comboboxChanged({ target, detail: { option } }) {
    if (!target.querySelector('input[name="disbursement[event_id]"]')) return

    // A new destination means a new set of transactions to pick from, and
    // there's nothing to pick from until one is chosen.
    this.pickButtonTarget.disabled = !option
    this.pickHintTarget.textContent = option
      ? `From ${option.label}`
      : "Pick who you're sending to first"
    this.setRepaid([])
    if (this.hasRepaymentPickerOutlet)
      this.repaymentPickerOutlet.setDestination(option?.value)
    this.setRepayable(option?.repayable !== false)
  }

  // Only members of the recipient can see, and so repay, its transactions.
  setRepayable(repayable) {
    this.repaymentRadioTarget.disabled = !repayable
    this.repaymentHintTarget.hidden = repayable
    if (!repayable && this.repaymentRadioTarget.checked) {
      this.repaymentRadioTarget.checked = false
      this.select()
    }
  }

  submit(event) {
    // The radios are hidden behind their labels, so the browser can't point
    // at them when none is picked.
    if (!this.type) {
      event.preventDefault()
      this.typesTarget.scrollIntoView({ behavior: 'smooth', block: 'start' })
      return
    }

    // The pick lives in a hidden field, which the browser won't validate.
    const missing = this.type === 'repayment' && !this.transactionsValue.length
    this.repaidErrorTarget.hidden = !missing
    if (missing) {
      event.preventDefault()
      this.repaidCardTarget.scrollIntoView({
        behavior: 'smooth',
        block: 'center',
      })
    }
  }
}
