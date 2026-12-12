import { Controller } from '@hotwired/stimulus'

const dollars = new Intl.NumberFormat('en-US', { maximumFractionDigits: 2 })

export default class extends Controller {
  static targets = ['example', 'calculator', 'amount', 'error', 'fee', 'net']

  connect() {
    this.calculate()
    this.calculatorTarget.hidden = false
    this.exampleTarget.hidden = true
  }

  get cents() {
    const text = this.amountTarget.value.trim()
    if (!/^\$?(?:\d{1,12}|\d{1,3}(?:,\d{3}){1,3})(?:\.\d{0,2})?$/.test(text))
      return null

    return Math.round(Number(text.replace(/[$,]/g, '')) * 100)
  }

  calculate() {
    const cents = this.cents
    const invalid = cents === null && this.amountTarget.value !== ''
    this.amountTarget.setAttribute('aria-invalid', String(invalid))
    this.errorTarget.hidden = !invalid
    const fee = Math.round((cents * 7) / 100)
    this.feeTarget.textContent =
      cents === null ? '–' : '$' + dollars.format(fee / 100)
    this.netTarget.textContent =
      cents === null ? '–' : '$' + dollars.format((cents - fee) / 100)
  }

  format() {
    const cents = this.cents
    if (cents !== null) this.amountTarget.value = dollars.format(cents / 100)
  }
}
