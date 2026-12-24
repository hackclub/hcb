import { Controller } from '@hotwired/stimulus'
import sparkline from '@fnando/sparkline'

export default class extends Controller {
  static targets = ['graph', 'balance', 'label', 'sizing']
  static values = {
    available: Number,
    slug: String,
  }

  renderBalance(amount) {
    return (
      '$' +
      (amount / 100)
        .toLocaleString('en-US', {
          style: 'currency',
          currency: 'USD',
        })
        .replace('$', '')
    )
  }

  connect() {
    const getDates = (start, end) => {
      const arr = []
      for (
        const day = new Date(start);
        day <= new Date(end);
        day.setDate(day.getDate() + 1)
      ) {
        arr.push(new Date(day))
      }
      return arr
    }

    fetch(`/${this.slugValue}/balance_by_date`)
      .then(r => r.json())
      .then(jsonData => {
        const { balanceTrend, balanceByDate: rawBalanceByDate } = jsonData
        this.initial = {
          balance: this.balanceTarget.textContent + '',
        }

        let maxBalance = 0
        let balances = []
        const today = new Date(new Date().setHours(0, 0, 0, 0))
          .toISOString()
          .split('T')[0]

        const entries = Object.entries(rawBalanceByDate)
        entries.sort((a, b) => new Date(b[0]) - new Date(a[0]))
        const balanceByDate = Object.fromEntries(entries)

        for (const date in balanceByDate) {
          const value =
            date == today
              ? this.availableValue
              : parseFloat(balanceByDate[date])

          const mostRecentDate = balances[balances.length - 1]?.date
          const range = getDates(new Date(date), new Date(mostRecentDate))
          range.pop()
          range.shift()
          range.reverse()
          for (const d of range) {
            const date = d.toISOString().split('T')[0]
            balances.push({
              date,
              value: value,
            })
          }

          balances.push({
            date,
            value,
          })

          if (balanceByDate[date] > maxBalance) maxBalance = value
        }

        this.balanceTrend = balanceTrend
        this.maxBalance = maxBalance
        this.balances = balances.slice(0, 365).reverse()

        // The sparkline is drawn in pixel coordinates, so it has to be redrawn
        // whenever the card changes width (sidebar, scrollbar, sibling frames
        // loading), not only when the window resizes. Observing delivers an
        // initial notification, which does the first draw.
        this.resizeObserver = new ResizeObserver(() => this.drawGraph())
        this.resizeObserver.observe(this.graphTarget.parentElement)
      })
  }

  disconnect() {
    this.resizeObserver?.disconnect()
  }

  drawGraph() {
    const width = this.graphTarget.getBoundingClientRect().width
    this.graphTarget.setAttribute('width', width + 'px')

    this.sizingTarget.textContent = this.renderBalance(this.maxBalance)

    this.graphTarget.innerHTML = ''
    this.graphTarget.classList.add(`sparkline--${this.balanceTrend}`)

    // Sparkline divides by the highest plotted value. With no positive
    // balance, mirror a full-height line to zero and keep the real hover data.
    const atBaseline = this.balances.every(({ value }) => value <= 0)
    this.graphTarget.classList.toggle('sparkline--baseline', atBaseline)
    sparkline(this.graphTarget, this.balances, {
      fetch: atBaseline ? () => 1 : undefined,
      interactive: true,
      onmousemove: this.update.bind(this),
      onmouseout: this.clear.bind(this),
    })
  }

  update(_, { date, value }) {
    this.balanceTarget.textContent = this.renderBalance(value)
    this.labelTarget.textContent = `Account balance on ${new Date(
      date
    ).toLocaleString('en-US', {
      month: 'short',
      day: 'numeric',
      year: 'numeric',
    })}`
  }

  clear() {
    this.labelTarget.textContent = 'Account balance'
    this.balanceTarget.textContent = this.initial.balance
  }
}
