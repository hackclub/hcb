import { Controller } from '@hotwired/stimulus'

// Picks several values from a menu. Each picked value is a badge holding a
// hidden input, and its option in the menu is checked.
//
// The menu controller shows a clone of the menu, so options are reached
// through targets, which include the clone.
export default class extends Controller {
  static targets = ['picked', 'badge', 'option']

  // Clicked an option in the menu.
  toggle({ currentTarget: { dataset } }) {
    if (this.badgeFor(dataset.value)) this.unpick(dataset.value)
    else this.pick(dataset.value, dataset.name)
  }

  // Clicked a picked value's remove button.
  remove({ currentTarget }) {
    this.unpick(currentTarget.closest('[data-value]').dataset.value)
  }

  pick(value, name) {
    const badge = this.badgeTarget.content.firstElementChild.cloneNode(true)
    badge.dataset.value = value
    badge.querySelector('input').value = value
    badge.querySelector('[data-label]').textContent = name
    this.pickedTarget.append(badge)
    this.check(value, true)
  }

  unpick(value) {
    this.badgeFor(value)?.remove()
    this.check(value, false)
  }

  check(value, picked) {
    this.optionTargets
      .filter(option => option.dataset.value === value)
      .forEach(option => {
        option.classList.toggle('menu__action--active', picked)
        option.setAttribute('aria-selected', picked)
      })
  }

  badgeFor(value) {
    return this.pickedTarget.querySelector(
      `[data-value="${CSS.escape(value)}"]`
    )
  }
}
