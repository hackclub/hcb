import { Controller } from '@hotwired/stimulus'

// Warns about, and blocks submitting, a country HCB can't support. `picker` is
// a country combobox (`ComboboxHelper#combobox_tag`).
export default class extends Controller {
  static targets = ['picker', 'warning', 'name']
  static values = { disallowed: Array }

  connect() {
    this.update()
  }

  update() {
    const value = this.pickerTarget.querySelector('input[type=hidden]').value
    const input = this.pickerTarget.querySelector('input[role=combobox]')
    const disallowed = this.disallowedValue.includes(value)

    this.warningTarget.hidden = !disallowed
    this.nameTarget.textContent = input.value
    input.setCustomValidity(
      disallowed ? 'HCB is not supported in this country' : ''
    )
  }
}
