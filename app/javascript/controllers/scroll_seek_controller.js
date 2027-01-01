import { Controller } from '@hotwired/stimulus'

export default class extends Controller {
  static targets = ['section', 'tab']

  connect() {
    this.listeners = new AbortController()
    const { signal } = this.listeners
    const sections = this.sectionTargets

    // Pair before filtering so a hidden payout method doesn't shift the receipt step.
    this.steps = this.tabTargets
      .map((tab, index) => ({ tab, section: sections[index] }))
      .filter(({ section }) => section?.getClientRects().length)

    this.steps.forEach(step => {
      const { tab, section } = step
      const seek = () => {
        this.activate(step)
        section.scrollIntoView({ block: 'start', inline: 'nearest' })
      }

      tab.setAttribute('role', 'button')
      tab.tabIndex = 0
      tab.addEventListener('click', seek, { signal })
      tab.addEventListener(
        'keydown',
        event => {
          if (event.key === 'Enter' || event.key === ' ') {
            event.preventDefault()
            seek()
          }
        },
        { signal }
      )
      section.addEventListener('focusin', () => this.activate(step), { signal })
    })

    this.handleScroll()
  }

  disconnect() {
    this.listeners.abort()
  }

  handleScroll() {
    if (!this.steps.length) return

    const atBottom =
      window.scrollY > 0 &&
      window.innerHeight + window.scrollY >=
        document.documentElement.scrollHeight - 1
    const margin = parseFloat(
      getComputedStyle(this.steps[0].section).scrollMarginTop
    )
    const current = atBottom
      ? this.steps.at(-1)
      : this.steps.findLast(
          ({ section }) => section.getBoundingClientRect().top <= margin + 1
        )

    this.activate(current || this.steps[0])
  }

  activate(current) {
    if (this.current === current) return
    this.current = current
    this.steps.forEach(step => {
      const active = step === current
      step.tab.classList.toggle('active', active)
      if (active) {
        step.tab.setAttribute('aria-current', 'step')
      } else {
        step.tab.removeAttribute('aria-current')
      }
    })
  }
}
