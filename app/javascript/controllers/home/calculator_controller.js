import { Controller } from '@hotwired/stimulus'
import { yearOneCosts } from '../../common/home_pricing'
import { USDollarNoCents as dollars } from '../../common/money'

function range(amounts) {
  return [...new Set(amounts)].map(dollars.format).join(' – ')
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
      row.querySelector('[data-cost]').textContent = range(cost)
      row.querySelector('[data-kept]').textContent = range(kept)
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
      return `${name} costs ${amounts('[data-cost]')}. You keep ${amounts('[data-kept]')}.`
    })
    this.statusTarget.textContent = [
      `Estimated year-one costs for ${this.raisedTarget.textContent} raised.`,
      ...summary,
      'Another fiscal sponsor may charge a minimum fee.',
      this.caveatTarget.hidden ? '' : this.caveatTarget.textContent.trim(),
    ]
      .join(' ')
      .trim()
  }
}
