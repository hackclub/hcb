import { Controller } from '@hotwired/stimulus'

export default class extends Controller {
  static targets = ['group', 'dot']

  connect() {
    this.index = this.groupTargets.findIndex(
      group => group.dataset.active === 'true'
    )
    this.motion = window.matchMedia(
      '(max-width: 599.98px) and (prefers-reduced-motion: no-preference)'
    )
    this.motion.addEventListener('change', this.rotate)
    this.rotate()
  }

  disconnect() {
    this.motion.removeEventListener('change', this.rotate)
    this.pause()
  }

  rotate = () => {
    this.pause()
    if (this.motion.matches && !this.element.matches(':focus-within')) {
      this.timer = setInterval(() => this.show(this.index + 1), 4000)
    }
  }

  pause() {
    clearInterval(this.timer)
  }

  select(event) {
    this.pause()
    this.show(this.dotTargets.indexOf(event.currentTarget))
  }

  startSwipe(event) {
    this.start = event.touches[0]
  }

  endSwipe(event) {
    if (!this.start) return
    const touch = event.changedTouches[0]
    const dx = touch.clientX - this.start.clientX
    const dy = touch.clientY - this.start.clientY
    this.start = null
    if (Math.abs(dx) > Math.max(35, Math.abs(dy)))
      this.show(this.index - Math.sign(dx))
  }

  show(index) {
    const groups = this.groupTargets
    this.index = (index + groups.length) % groups.length
    groups.forEach((group, i) => {
      group.dataset.active = i === this.index
    })
    this.dotTargets.forEach((dot, i) =>
      dot.setAttribute('aria-pressed', i === this.index)
    )
  }
}
