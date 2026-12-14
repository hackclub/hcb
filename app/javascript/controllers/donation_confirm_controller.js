import { Controller } from '@hotwired/stimulus'

// A fully prefilled donation link can ask for a "confirm these details" summary
// in place of the form's text inputs. The inputs are still in the form, hidden,
// so they're submitted either way; "Edit" swaps them back in for the summary.
export default class extends Controller {
  static targets = ['summary', 'fields']

  edit() {
    this.summaryTarget.hidden = true
    this.fieldsTargets.forEach(fields => (fields.hidden = false))
    this.fieldsTargets[0]?.querySelector('input')?.focus()
  }
}
