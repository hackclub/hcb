import { Controller } from '@hotwired/stimulus'

// Picks several values with a combobox. Each picked value is a badge holding
// a hidden input, and the combobox clears for the next pick.
export default class extends Controller {
  static targets = ['picked', 'badge']
  static outlets = ['combobox']

  pick({ detail: { option } }) {
    if (!option) return
    if (!this.badgeFor(option.value)) {
      const badge = this.badgeTarget.content.firstElementChild.cloneNode(true)
      badge.dataset.value = option.value
      badge.querySelector('input').value = option.value
      badge.querySelector('[data-label]').textContent = option.label
      this.pickedTarget.append(badge)
    }
    this.comboboxOutlet.clear()
  }

  remove({ currentTarget }) {
    currentTarget.closest('[data-value]').remove()
  }

  badgeFor(value) {
    return this.pickedTarget.querySelector(
      `[data-value="${CSS.escape(value)}"]`
    )
  }
}
