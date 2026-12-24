import { Controller } from '@hotwired/stimulus'
import { yearOneCosts } from '../../common/home_pricing'
import { USDollarNoCents as dollars } from '../../common/money'

function range(amounts) {
  return [...new Set(amounts)]
    .map(dollars.format)
    .join(amounts[0] < 0 ? ' to ' : ' – ')
}

export default class extends Controller {
  static values = { pricing: Object }
  static targets = ['budget', 'raised', 'row', 'caveat', 'status', 'preset']

  connect() {
    this.compute()
  }

  preset({ currentTarget }) {
    this.budgetTarget.value = currentTarget.dataset.budget
    this.compute()
    this.announce()
  }

  compute() {
    const input = this.budgetTarget
    const raised = input.valueAsNumber
    const pricing = this.pricingValue
    const costs = yearOneCosts(raised, pricing)
    this.caveatTarget.hidden = raised >= pricing.nonprofit[0].raised
    const amount = dollars.format(raised)
    input.setAttribute('aria-valuetext', amount)
    this.raisedTarget.textContent = amount
    for (const row of this.rowTargets) {
      const cost = costs[row.dataset.plan]
      const kept = cost.map(value => raised - value).reverse()
      const minimum = row.querySelector('[data-minimum]')
      const unknown = minimum && raised === 0
      if (minimum) {
        minimum.classList.toggle('is-caution', !this.caveatTarget.hidden)
        minimum.textContent = unknown
          ? 'Minimum fees may apply even at $0.'
          : 'A minimum fee may apply.'
      }
      row.querySelector('[data-cost]').textContent = unknown
        ? 'Varies'
        : range(cost)
      const net = row.querySelector('[data-kept]')
      net.parentElement.hidden = Boolean(unknown)
      net.parentElement.classList.toggle('is-caution', kept[0] < 0)
      row.querySelector('[data-net-label]').textContent =
        kept[0] < 0 ? 'Net' : 'You keep'
      net.textContent = range(kept)
    }
    for (const button of this.presetTargets) {
      button.setAttribute(
        'aria-pressed',
        String(Number(button.dataset.budget) === raised)
      )
    }
  }

  announce() {
    const summary = this.rowTargets.map(row => {
      const name = row.querySelector('dt > span').textContent
      const amounts = selector =>
        row.querySelector(selector).textContent.replace(' – ', ' to ')
      if (row.querySelector('[data-kept]').parentElement.hidden) {
        return `${name} costs vary. Minimum fees may apply even at $0.`
      }
      const label = row.querySelector('[data-net-label]').textContent
      return `${name} costs ${amounts('[data-cost]')}. ${label} ${amounts('[data-kept]')}.`
    })
    this.statusTarget.textContent = [
      `Estimated year-one costs for ${this.raisedTarget.textContent} raised.`,
      ...summary,
      this.caveatTarget.hidden
        ? 'Another fiscal sponsor may charge a minimum fee.'
        : '',
      this.caveatTarget.hidden ? '' : this.caveatTarget.textContent.trim(),
    ]
      .join(' ')
      .trim()
  }
}
