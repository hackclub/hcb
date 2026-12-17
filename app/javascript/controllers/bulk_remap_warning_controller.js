import { Controller } from '@hotwired/stimulus'

// On the admin ledger, swaps the bulk-map button's confirmation for the
// type-to-confirm one (see confirm.js) while any checked transaction was first
// mapped in a previous month. `stale` targets are those transactions'
// checkboxes, each with its transaction's id in `data-transaction-id`.
export default class extends Controller {
  static targets = ['stale', 'submit']

  connect() {
    this.defaultMessage = this.submitTarget.dataset.turboConfirm
    this.update()
  }

  update() {
    const ids = this.staleTargets
      .filter(checkbox => checkbox.checked)
      .map(checkbox => `#${checkbox.dataset.transactionId}`)
    const data = this.submitTarget.dataset

    if (ids.length === 0) {
      data.turboConfirm = this.defaultMessage
      delete data.turboConfirmDanger
      delete data.turboConfirmTypePhrase
      delete data.turboConfirmAfterMessage
      return
    }

    const one = ids.length === 1
    const transactions = `${one ? 'transaction' : 'transactions'} ${ids.join(', ')}`

    data.turboConfirm = `⚠️ ${one ? 'One of the selected transactions was' : `${ids.length} of the selected transactions were`} first mapped in a previous month (${ids.join(', ')}). Remapping transactions mapped in previous months may disrupt our accounting. Are you absolutely sure you want to bulk map ${one ? 'it' : 'them'}?`
    data.turboConfirmDanger = 'true'
    data.turboConfirmTypePhrase = `REMAP ${ids.length} ${one ? 'TRANSACTION' : 'TRANSACTIONS'}`
    data.turboConfirmAfterMessage = `Please contact Sierra in the #hcb-ops channel to let her know you remapped ${transactions}.`
  }
}
