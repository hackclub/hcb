import { Controller } from '@hotwired/stimulus'
import { Turbo } from '@hotwired/turbo-rails'

const nextDay = date => {
  const day = new Date(`${date}T00:00:00Z`)
  day.setUTCDate(day.getUTCDate() + 1)
  return day.toISOString().slice(0, 10)
}

const toCents = amount => Math.round(Number(amount) * 100)

const toBase64Url = text =>
  btoa(String.fromCharCode(...new TextEncoder().encode(text)))
    .replace(/\+/g, '-')
    .replace(/\//g, '_')
    .replace(/=+$/, '')

export default class extends Controller {
  static values = { filters: Object }

  apply({ params: { changes } }) {
    this.visit(changes)
  }

  filterDates(event) {
    event.preventDefault()
    const { start, end } = Object.fromEntries(new FormData(event.target))

    this.visit({
      start: start ? { datetime: { $gte: start } } : null,
      end: end ? { datetime: { $lt: nextDay(end) } } : null,
    })
  }

  filterAmounts(event) {
    event.preventDefault()
    const { minimum_amount: minimum, maximum_amount: maximum } =
      Object.fromEntries(new FormData(event.target))

    this.visit({
      minimum_amount: minimum
        ? {
            $or: [
              { amount_cents: { $gte: toCents(minimum) } },
              { amount_cents: { $lte: -toCents(minimum) } },
            ],
          }
        : null,
      maximum_amount: maximum
        ? {
            amount_cents: {
              $lte: toCents(maximum),
              $gte: -toCents(maximum),
            },
          }
        : null,
    })
  }

  visit(changes) {
    const filters = Object.fromEntries(
      Object.entries({ ...this.filtersValue, ...changes }).filter(
        ([, clause]) => clause
      )
    )
    const url = new URL(window.location.href)
    url.searchParams.delete('page')
    if (Object.keys(filters).length > 0) {
      url.searchParams.set('filters', toBase64Url(JSON.stringify(filters)))
    } else {
      url.searchParams.delete('filters')
    }
    Turbo.visit(url.href)
  }
}
