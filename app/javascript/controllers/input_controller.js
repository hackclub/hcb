import { Controller } from '@hotwired/stimulus'

export default class extends Controller {
  static targets = ['input']
  static values = { suggestion: String }

  connect() {
    if (!this.hasSuggestionValue) return

    this.inputTarget.value = this.suggestionValue
    if (document.activeElement === this.inputTarget) this.select()
  }

  select() {
    this.inputTarget.select()
  }

  focus() {
    this.inputTarget.focus()
  }
}
