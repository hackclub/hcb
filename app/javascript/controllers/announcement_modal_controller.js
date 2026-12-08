import { Controller } from '@hotwired/stimulus'
import { closeModal } from '../modal'

export default class extends Controller {
  static values = { blockId: Number }
  static targets = ['input', 'errors']
  static outlets = ['tiptap']

  donationSummary() {
    const parameters = this.getDateParameters()
    if (!parameters) return

    this.tiptapOutlet
      .block(
        'Announcement::Block::DonationSummary',
        parameters,
        this.blockIdValue
      )
      .then(this.handleErrors.bind(this))
  }

  hcbCode() {
    const parameters = {
      hcb_code: this.inputTarget.value.split('/').at(-1),
    }

    this.tiptapOutlet
      .block('Announcement::Block::HcbCode', parameters, this.blockIdValue)
      .then(this.handleErrors.bind(this))
  }

  topMerchants() {
    const parameters = this.getDateParameters()
    if (!parameters) return

    this.tiptapOutlet
      .block('Announcement::Block::TopMerchants', parameters, this.blockIdValue)
      .then(this.handleErrors.bind(this))
  }

  topCategories() {
    const parameters = this.getDateParameters()
    if (!parameters) return

    this.tiptapOutlet
      .block(
        'Announcement::Block::TopCategories',
        parameters,
        this.blockIdValue
      )
      .then(this.handleErrors.bind(this))
  }

  topTags() {
    const parameters = this.getDateParameters()
    if (!parameters) return

    this.tiptapOutlet
      .block('Announcement::Block::TopTags', parameters, this.blockIdValue)
      .then(this.handleErrors.bind(this))
  }

  topUsers() {
    const parameters = this.getDateParameters()
    if (!parameters) return

    this.tiptapOutlet
      .block('Announcement::Block::TopUsers', parameters, this.blockIdValue)
      .then(this.handleErrors.bind(this))
  }

  handleErrors(errors, input = null) {
    if (errors) {
      this.clearErrors()
      this.errorsTarget.innerText = errors.join(' ')
      this.errorsTarget.parentElement.classList.remove('hidden')
      if (input) {
        input.setAttribute('aria-invalid', 'true')
        input.setAttribute('aria-describedby', this.errorsTarget.id)
        input.focus()
      }
    } else {
      if (this.hasInputTarget) this.inputTarget.value = ''
      this.clearErrors()
      closeModal(this.element)
    }
  }

  // On any edit or close (see announcements/modals/_modal_shell), so a fixed
  // mistake isn't still flagged
  clearErrors() {
    this.errorsTarget.parentElement.classList.add('hidden')
    this.element
      .querySelectorAll(`[aria-describedby="${this.errorsTarget.id}"]`)
      .forEach(input => {
        input.removeAttribute('aria-describedby')
        // The picker flags dates it can't use itself; this was a missing one
        input.setAttribute('aria-invalid', input.validity.customError)
      })
  }

  // From the date range picker in announcements/modals/_date_inputs. Shows
  // what's wrong and returns null if the dates can't be used. A blank end is
  // saved as the day it's added (Announcement::Block::HasEndDate).
  getDateParameters() {
    const start = this.element.querySelector('[name="start_date"]')
    const end = this.element.querySelector('[name="end_date"]')
    if (!start || !end) return null

    // The picker flags typed dates it can't use (see its #validate)
    const invalid = [start, end].find(input => !input.checkValidity())
    if (invalid) {
      this.handleErrors(
        [`${invalid.getAttribute('aria-label')}: ${invalid.validationMessage}`],
        invalid
      )
      return null
    }
    // Donation summaries have no "Earliest"
    if (!start.value && start.closest('[data-start-required]')) {
      this.handleErrors(['Pick a start date.'], start)
      return null
    }

    return { start_date: start.value, end_date: end.value }
  }
}
