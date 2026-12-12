import { Controller } from '@hotwired/stimulus'

const wholeDollars = new Intl.NumberFormat('en-US', {
  maximumFractionDigits: 0,
})
const exactDollars = new Intl.NumberFormat('en-US', {
  minimumFractionDigits: 2,
  maximumFractionDigits: 2,
})

const MULTIPLIERS = { k: 1_000, m: 1_000_000, b: 1_000_000_000 }
const MAX_CENTS = 999_999_999_999_99

// Accept either:
// - plain or US-grouped numbers with optional up-to-2 decimal places (500000, $500,000, 12,345.67)
// - ungrouped numbers with a terminal k/m/b shorthand (500k, 1.5M, $2m)
// Reject ambiguous inputs like 1,5M (European decimal comma), 500,00, 5$00, or 2 3.
const VALID_AMOUNT =
  /^\$?(?:(?<grouped>\d{1,3}(?:,\d{3}){1,3})(?<groupedDec>\.\d{0,2})?|(?<plain>\d{1,12})(?<plainDec>\.\d{0,2})?(?<suffix>[kmb])?)$/i

function formatCents(cents) {
  return (
    '$' +
    (cents % 100 === 0
      ? wholeDollars.format(cents / 100)
      : exactDollars.format(cents / 100))
  )
}

export default class extends Controller {
  static targets = ['example', 'calculator', 'amount', 'error', 'fee', 'net']

  connect() {
    this.calculate()
    this.calculatorTarget.hidden = false
    this.exampleTarget.hidden = true
  }

  get cents() {
    const raw = this.amountTarget.value.trim()
    if (raw === '') return null

    const match = raw.match(VALID_AMOUNT)
    if (!match) return null

    const { grouped, groupedDec, plain, plainDec, suffix } = match.groups
    const numberText = grouped
      ? grouped.replace(/,/g, '') + (groupedDec || '')
      : plain + (plainDec || '')
    const multiplier = suffix ? MULTIPLIERS[suffix.toLowerCase()] : 1
    const value = Number(numberText) * multiplier
    if (!Number.isFinite(value)) return null

    const cents = Math.round(value * 100)
    if (cents > MAX_CENTS) return null

    return cents
  }

  calculate() {
    const cents = this.cents
    const empty = this.amountTarget.value.trim() === ''
    const invalid = cents === null && !empty
    this.amountTarget.setAttribute('aria-invalid', String(invalid))
    this.errorTarget.hidden = !invalid
    if (cents === null) {
      this.feeTarget.textContent = '–'
      this.netTarget.textContent = '–'
      return
    }

    // Match Event#total_fees_v2_cents, which rounds accumulated fees upward.
    const fee = Math.ceil((cents * 7) / 100)
    this.feeTarget.textContent = formatCents(fee)
    this.netTarget.textContent = formatCents(cents - fee)
  }

  format() {
    const cents = this.cents
    if (cents === null) return

    this.amountTarget.value =
      cents % 100 === 0
        ? wholeDollars.format(cents / 100)
        : exactDollars.format(cents / 100)
  }
}
