import { Controller } from '@hotwired/stimulus'
import { USDollar } from '../common/money'

export default class extends Controller {
  static targets = ['summary', 'submit', 'form', 'ids']
  static values = { cents: Number, recipient: String, sender: String }

  selectionChanged(event) {
    event.preventDefault()
    const { transactions, cents } = event.detail
    const count = transactions.length
    const amount = USDollar.format(this.centsValue / 100)
    const total = USDollar.format(cents / 100)
    const link = count === 1 && cents >= this.centsValue
    const split = count > 0 && !link && cents <= this.centsValue
    const remainder =
      cents < this.centsValue
        ? USDollar.format((this.centsValue - cents) / 100)
        : null

    let summary
    if (!count) {
      summary = `Pick one expense, or several totaling up to ${amount}`
    } else if (link) {
      summary = `${total} left to repay · Ready to link to this ${amount} transfer`
    } else {
      let hint = 'Matches transfer'
      if (remainder) hint = `${remainder} left over as an internal transfer`
      if (!split) hint = `Remove expenses to stay within ${amount}`
      summary = `${total} of ${amount} · ${hint}`
    }
    this.summaryTarget.textContent = `${count} selected · ${summary}`
    this.submitTarget.disabled =
      this.formTarget.hasAttribute('aria-busy') || (!link && !split)
    if (link) {
      this.submitTarget.value = 'Link to expense'
      this.formTarget.dataset.turboConfirm = transactions[0].confirm
    } else if (split) {
      const repayments = count === 1 ? '1 repayment' : `${count} repayments`
      this.submitTarget.value = `Request ${repayments}${remainder ? ' + remainder' : ''}`
      this.formTarget.dataset.turboConfirm = this.splitConfirmation(
        count,
        repayments,
        amount,
        total,
        remainder
      )
    } else {
      this.submitTarget.value = 'Select expenses'
      delete this.formTarget.dataset.turboConfirm
    }

    this.idsTarget.replaceChildren(
      ...transactions.map(({ id }) => {
        const input = document.createElement('input')
        input.type = 'hidden'
        input.name = 'other_ledger_item_ids[]'
        input.value = id
        return input
      })
    )
  }

  splitConfirmation(count, repayments, amount, total, remainder) {
    const direction = `from ${this.senderValue} to ${this.recipientValue}`
    const reversal = `HCB will request a ${amount} transfer from ${this.recipientValue} back to ${this.senderValue}`
    const review = `there is no fiscal sponsorship fee, and neither organization's balance will change. HCB staff will review these transfers together and approve or reject them all at once.`
    if (!remainder) {
      return `Replace this ${amount} transfer with ${repayments}? ${reversal}, plus ${count} new repayment transfers ${direction}, one per expense. Each repayment takes its expense's category, ${review}`
    }

    const transfers =
      count === 1
        ? `a ${total} repayment transfer`
        : `${count} repayment transfers totaling ${total} (one per expense)`
    const leftover = `a ${remainder} internal transfer`
    return `Replace this ${amount} transfer with ${repayments} (${total}) and ${leftover}? ${reversal}, plus ${transfers} and ${leftover} ${direction}. ${count === 1 ? 'The' : 'Each'} repayment takes its expense's category, ${review}`
  }
}
