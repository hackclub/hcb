import { USDollar, USDollarNoCents } from './money'

const MULTIPLIERS = { k: 1_000, m: 1_000_000, b: 1_000_000_000 }
const MAX_CENTS = 999_999_999_999_99

// Accept either:
// - plain or US-grouped numbers with optional up-to-2 decimal places (500000, $500,000, 12,345.67)
// - ungrouped numbers with a terminal k/m/b shorthand (500k, 1.5M, $2m)
// Reject ambiguous inputs like 1,5M (European decimal comma), 500,00, 5$00, or 2 3.
const VALID_AMOUNT =
  /^\$?(?:(?<grouped>\d{1,3}(?:,\d{3}){1,3})(?<groupedDec>\.\d{0,2})?|(?<plain>\d{1,12})(?<plainDec>\.\d{0,2})?(?<suffix>[kmb])?)$/i

export function formatCents(cents) {
  const formatter = cents % 100 === 0 ? USDollarNoCents : USDollar
  return formatter.format(cents / 100)
}

export function parseGrantCents(input) {
  const raw = input.trim()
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
