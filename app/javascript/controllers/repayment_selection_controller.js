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
    const split = count > 1 && cents === this.centsValue

    let summary
    if (!count) {
      summary = `Pick one expense (at least ${amount}) or several totaling ${amount}`
    } else if (link) {
      summary = `${total} left to repay · Ready to link to this ${amount} transfer`
    } else {
      let hint = 'Matches transfer'
      if (cents < this.centsValue)
        hint = `Pick more expenses to reach ${amount}`
      if (cents > this.centsValue) hint = `Remove expenses to match ${amount}`
      summary = `${total} of ${amount} · ${hint}`
    }
    this.summaryTarget.textContent = `${count} selected · ${summary}`
    this.submitTarget.disabled =
      this.formTarget.hasAttribute('aria-busy') || (!link && !split)
    this.submitTarget.value = link
      ? 'Link to expense'
      : split
        ? `Request reversal and ${count} repayments`
        : 'Select expenses'

    if (link) {
      this.formTarget.dataset.turboConfirm = transactions[0].confirm
    } else if (split) {
      this.formTarget.dataset.turboConfirm = `Replace this ${amount} transfer with ${count} repayments? HCB will request a ${amount} transfer from ${this.recipientValue} back to ${this.senderValue}, plus ${count} new repayment transfers from ${this.senderValue} to ${this.recipientValue}, one per expense. Each repayment takes its expense's category, there is no fiscal sponsorship fee, and neither organization's balance will change. HCB staff will review these transfers together and approve or reject them all at once.`
    } else {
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
}
