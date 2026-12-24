import { Controller } from '@hotwired/stimulus'

const labels = {
  integrations:
    'Finding transactions and uploading receipts in ChatGPT via MCP',
  cards: 'Buying supplies and adding a receipt',
  books: 'A sample public ledger in Transparency Mode',
  donations: 'Receiving a donation and tracking your balance',
  reimbursements: 'Reimbursing a teammate for a hotel stay',
  contractors: 'Paying an illustrator for a winter cover',
}

export default class extends Controller {
  show({ currentTarget }) {
    const value = currentTarget.dataset.show
    const expanded = currentTarget.getAttribute('aria-expanded') !== 'true'
    const q = selector => this.element.querySelector(selector)
    const demo = q('.hcb-demo')
    if (!Object.hasOwn(labels, value)) return
    const opened = expanded ? value : ''
    this.element.querySelectorAll('.hcb-choice button').forEach(button => {
      const selected = button.dataset.show === opened
      button.setAttribute('aria-expanded', String(selected))
      const panel = q('#' + button.getAttribute('aria-controls'))
      if (panel) {
        panel.dataset.open = String(selected)
        panel.setAttribute('aria-hidden', String(!selected))
      }
    })
    demo.dataset.show = value
    this.element.querySelectorAll('.hcb-window').forEach(win => {
      const active = win.dataset.img === value
      win.classList.toggle('is-active', active)
      win.setAttribute('aria-hidden', String(!active))
      win.inert = !active
    })
    q('#hc-demo-caption').textContent = labels[value]
  }
}
