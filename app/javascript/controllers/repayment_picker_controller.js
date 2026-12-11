import { Controller } from '@hotwired/stimulus'
import { closeModal } from '../modal'

// The modal on the transfer form listing the recipient's transactions that can
// be repaid. The selection is announced as `repayment-picker:select`, which the
// transfer-type controller listens for on the document: the modal is rendered
// outside the form, since it has a form of its own.
export default class extends Controller {
  static targets = ['form', 'destination', 'frame', 'filters', 'filterToggle']

  // A new recipient means a new set of transactions, so the filters for the old
  // one no longer apply.
  setDestination(destinationEventId) {
    this.formTarget.reset()
    this.destinationTarget.value = destinationEventId || ''
    this.dispatch('reset')

    if (destinationEventId) {
      const url = new URL(this.formTarget.action, window.location.origin)
      url.searchParams.set('destination_event_id', destinationEventId)
      this.frameTarget.src = url.toString()
    } else {
      this.frameTarget.removeAttribute('src')
    }
  }

  // The transfer form removed a transaction, so its checkbox here unchecks.
  setSelection(transactions) {
    this.dispatch('set', { detail: transactions })
  }

  selectionChanged({ detail }) {
    this.dispatch('select', { detail })
  }

  toggleFilters() {
    const open = this.filtersTarget.hidden
    this.filtersTarget.hidden = !open
    this.filterToggleTarget.setAttribute('aria-expanded', open)
  }

  done() {
    closeModal(this.element)
  }
}
