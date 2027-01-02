import { Controller } from '@hotwired/stimulus'

export default class extends Controller {
  static targets = ['month', 'day', 'year', 'hidden']
  static values = { initial: String, pickerId: String }

  connect() {
    this._onPick = event => {
      if (event.target.dataset.pickerId !== this.pickerIdValue) return
      if (event.detail.start) this.#applyDate(event.detail.start)
    }
    document.addEventListener('date-range-picker:change', this._onPick)

    const match = String(this.initialValue || '').match(
      /^(\d{2})\/(\d{2})\/(\d{4})$/
    )
    if (match) {
      const [, month, day, year] = match
      this.monthTarget.value = month
      this.dayTarget.value = day
      this.yearTarget.value = year
    }
    this.#paint()
    this.#syncHidden()
  }

  disconnect() {
    document.removeEventListener('date-range-picker:change', this._onPick)
  }

  onMonthInput(event) {
    event.target.value = event.target.value.replace(/\D/g, '').slice(0, 2)
    this.#paint()
    this.#syncHidden()
    if (event.target.value.length === 2) this.dayTarget.focus()
  }

  onDayInput(event) {
    event.target.value = event.target.value.replace(/\D/g, '').slice(0, 2)
    this.#paint()
    this.#syncHidden()
    if (event.target.value.length === 2) this.yearTarget.focus()
  }

  onYearInput(event) {
    event.target.value = event.target.value.replace(/\D/g, '').slice(0, 4)
    this.#paint()
    this.#syncHidden()
  }

  // A month or day typed as one digit ("5") is shown the way it's sent ("05")
  pad(event) {
    const value = event.target.value
    if (value.length !== 1 || value === '0') return
    event.target.value = value.padStart(2, '0')
    this.#syncHidden()
  }

  onKeydown(event) {
    if (event.key !== 'Backspace') return
    if (event.target === this.dayTarget && event.target.value === '') {
      event.preventDefault()
      this.monthTarget.focus()
    } else if (event.target === this.yearTarget && event.target.value === '') {
      event.preventDefault()
      this.dayTarget.focus()
    }
  }

  #applyDate(date) {
    this.monthTarget.value = String(date.getMonth() + 1).padStart(2, '0')
    this.dayTarget.value = String(date.getDate()).padStart(2, '0')
    this.yearTarget.value = String(date.getFullYear())
    this.#paint()
    this.#syncHidden()
  }

  #syncHidden() {
    // One digit counts too: the form can be submitted with Enter before the box is padded on blur
    const month = this.monthTarget.value.padStart(2, '0')
    const day = this.dayTarget.value.padStart(2, '0')
    const year = this.yearTarget.value
    const value =
      this.monthTarget.value !== '' &&
      this.dayTarget.value !== '' &&
      year.length === 4
        ? `${month}/${day}/${year}`
        : ''
    this.hiddenTarget.value = value
    // The menu builds a fresh calendar from this one each time it opens, so it opens on the date typed here
    const picker = this.element
      .closest('[data-controller~="menu"]')
      ?.querySelector('[data-controller~="date-range-picker"]')
    if (picker) picker.dataset.dateRangePickerInitialStartValue = value
    this.hiddenTarget.dispatchEvent(new Event('change', { bubbles: true }))
  }

  #paint() {
    for (const segment of [this.monthTarget, this.dayTarget, this.yearTarget]) {
      segment.classList.toggle('text-gray-400', segment.value === '')
      segment.classList.toggle('dark:text-gray-600', segment.value === '')
      segment.classList.toggle('text-gray-800', segment.value !== '')
      segment.classList.toggle('dark:text-white', segment.value !== '')
    }
  }
}
