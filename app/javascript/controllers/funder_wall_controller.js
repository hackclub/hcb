import { Controller } from '@hotwired/stimulus'

// Shows six funder logos in fixed slots and swaps one at a time, alternating
// rows so neighbouring logos never change together.
const SLOT_ORDER = [0, 4, 2, 3, 1, 5]

export default class extends Controller {
  static targets = [
    'wall',
    'controls',
    'toggle',
    'playIcon',
    'pauseIcon',
    'status',
  ]
  static values = { interval: { type: Number, default: 2200 } }

  connect() {
    const items = [...this.wallTarget.children]
    if (items.length <= SLOT_ORDER.length) return

    this.queue = items.slice(SLOT_ORDER.length)
    this.queue.forEach(item => item.remove())
    this.cursor = 0
    this.inView = false
    this.motion = window.matchMedia('(prefers-reduced-motion: reduce)')

    this.schedule = this.schedule.bind(this)
    this.onMotionChange = event => this.setPaused(event.matches)
    this.motion.addEventListener('change', this.onMotionChange)
    document.addEventListener('visibilitychange', this.schedule)
    this.observer = new IntersectionObserver(([entry]) => {
      this.inView = entry.isIntersecting
      this.schedule()
    })
    this.observer.observe(this.wallTarget)

    this.controlsTarget.hidden = false
    this.setPaused(this.motion.matches)
  }

  disconnect() {
    if (!this.queue) return

    clearInterval(this.timer)
    this.observer.disconnect()
    this.motion.removeEventListener('change', this.onMotionChange)
    document.removeEventListener('visibilitychange', this.schedule)
    // Put every logo back so Turbo's cached snapshot reconnects with the full list.
    this.wallTarget
      .querySelectorAll('img[aria-hidden]')
      .forEach(img => img.remove())
    this.wallTarget.append(...this.queue)
    this.controlsTarget.hidden = true
    this.statusTarget.textContent = ''
    this.queue = null
  }

  toggle() {
    this.setPaused(!this.paused)
  }

  next() {
    for (let i = 0; i < SLOT_ORDER.length; i++) this.rotate(false)
    const names = [
      ...this.wallTarget.querySelectorAll('img:not([aria-hidden])'),
    ].map(img => img.alt)
    this.statusTarget.textContent = `Showing ${names.join(', ')}.`
    this.schedule()
  }

  setPaused(paused) {
    this.paused = paused
    const label = paused ? 'Play logo rotation' : 'Pause logo rotation'
    this.toggleTarget.setAttribute('aria-label', label)
    this.toggleTarget.title = label
    this.playIconTarget.toggleAttribute('hidden', !paused)
    this.pauseIconTarget.toggleAttribute('hidden', paused)
    this.schedule()
  }

  schedule() {
    clearInterval(this.timer)
    if (this.paused || !this.inView || document.hidden) return

    this.timer = setInterval(() => {
      if (!this.wallTarget.matches(':hover, :focus-within')) this.rotate(true)
    }, this.intervalValue)
  }

  rotate(animate) {
    const previous = this.wallTarget.children[SLOT_ORDER[this.cursor]]
    const next = this.queue.shift()
    previous.querySelector('img[aria-hidden]')?.remove()
    previous.replaceWith(next)
    this.queue.push(previous)
    this.cursor = (this.cursor + 1) % SLOT_ORDER.length
    if (!animate || this.motion.matches || !next.animate) return

    // Fade the outgoing logo out as a decorative copy while the new link fades in.
    const fading = previous.querySelector('img').cloneNode()
    fading.alt = ''
    fading.setAttribute('aria-hidden', 'true')
    next.firstElementChild.append(fading)
    const timing = { duration: 480, easing: 'ease-in-out' }
    next
      .querySelector('img:not([aria-hidden])')
      .animate(
        [
          { opacity: 0, transform: 'translateY(5px)' },
          { transform: 'translateY(0)' },
        ],
        timing
      )
    const exit = fading.animate(
      [
        { transform: 'translateY(0)' },
        { opacity: 0, transform: 'translateY(-5px)' },
      ],
      timing
    )
    exit.onfinish = exit.oncancel = () => fading.remove()
  }
}
