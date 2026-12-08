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

  handleErrors(errors) {
    if (errors) {
      this.errorsTarget.innerText = errors.join('')
      this.errorsTarget.parentElement.classList.remove('hidden')
    } else {
      if (this.hasInputTarget) this.inputTarget.value = ''
      this.errorsTarget.parentElement.classList.add('hidden')
      closeModal(this.element)
    }
  }

  // From the date range picker in announcements/modals/_date_inputs. Shows
  // what's wrong and returns null if the dates can't be used.
  getDateParameters() {
    const start = this.element.querySelector('[name="start_date"]')
    const end = this.element.querySelector('[name="end_date"]')
    if (!start || !end) return null

    // The picker flags typed dates it can't parse (keep-invalid)
    const invalid = [start, end].find(input => !input.checkValidity())
    if (invalid) {
      this.handleErrors([
        `${invalid.getAttribute('aria-label')}: ${invalid.validationMessage}`,
      ])
      return null
    }
    // A missing end would be saved as "" and read as a moving "today"
    if (!end.value) {
      this.handleErrors(['Pick an end date.'])
      return null
    }

    return { start_date: start.value, end_date: end.value }
  }
}
