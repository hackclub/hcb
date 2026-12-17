import { Controller } from '@hotwired/stimulus'

export default class extends Controller {
  static targets = ['summary', 'submit', 'form']
  changed() {
    const checks = [...this.element.querySelectorAll('input[type=checkbox]:checked')]
    const total = checks.reduce((sum, c) => sum + Math.round(Number(c.dataset.transactionSelectionAmountParam) * 100), 0)
    const transfer = Number(this.element.dataset.repaymentSelectionAmount || 0)
    const fits = checks.length === 1 ? total >= transfer : total === transfer
    this.submitTarget.disabled = !checks.length || !fits
    this.submitTarget.value = checks.length === 1 && fits ? 'Link to expense' : checks.length > 1 && fits ? `Reverse and request ${checks.length} repayments` : 'Select expenses'
    this.summaryTarget.textContent = `${checks.length} selected · $${(total / 100).toFixed(2)}${fits ? ' · Matches transfer' : ` of $${(transfer / 100).toFixed(2)} · Pick more expenses to reach transfer amount`}`
    this.formTarget.querySelectorAll('input[name="other_ledger_item_ids[]"]').forEach(e => e.remove())
    checks.forEach(c => { const i = document.createElement('input'); i.type='hidden'; i.name='other_ledger_item_ids[]'; i.value=c.value; this.formTarget.append(i) })
  }
}
