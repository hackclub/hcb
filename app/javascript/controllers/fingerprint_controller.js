import { Controller } from '@hotwired/stimulus'
import fingerprint from '../common/fingerprint'

const MAX_WAIT_MS = 1000

// Fills in the hidden device fields. They decide whether to email someone about
// a new device, so a form submitted before they're ready waits for them briefly.
export default class extends Controller {
  static targets = ['field']

  connect() {
    this.settled = false
    this.waiting = false
    this.ready = fingerprint()
      .then(values =>
        this.fieldTargets.forEach(
          field => (field.value = values[field.name] ?? '')
        )
      )
      .catch(e => console.error(e))
      .finally(() => (this.settled = true))
  }

  async submit(event) {
    if (this.settled) return

    event.preventDefault()
    event.stopImmediatePropagation()
    if (this.waiting) return

    this.waiting = true
    await Promise.race([
      this.ready,
      new Promise(resolve => setTimeout(resolve, MAX_WAIT_MS)),
    ])
    this.settled = true
    this.waiting = false

    if (this.element.isConnected) this.element.requestSubmit(event.submitter)
  }
}
