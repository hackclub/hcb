import { Controller } from '@hotwired/stimulus'

// Highlight the section crossing the sticky index as the reader scrolls,
// and expand any deep-linked FAQ item on load or hashchange.
export default class extends Controller {
  connect() {
    this.sections = Array.from(this.element.querySelectorAll('a'), link => ({
      link,
      heading: document.querySelector(link.hash + ' h2'),
    }))
    this.update()
    this.revealAnswer()
  }

  revealAnswer() {
    const id = window.location.hash.slice(1)
    if (!id) return
    const target = document.getElementById(id)
    if (target?.matches('#questions details')) {
      target.open = true
    }
  }

  update() {
    if (!this.element.offsetWidth || this.sections.length === 0) return

    const atBottom =
      window.innerHeight + window.scrollY >=
      document.documentElement.scrollHeight - 2
    const threshold = this.element.getBoundingClientRect().top + 64
    const current = atBottom
      ? this.sections[this.sections.length - 1]
      : this.sections.findLast(
          ({ heading }) =>
            heading && heading.getBoundingClientRect().top <= threshold
        ) || this.sections[0]

    if (this.current === current.link) return
    this.current?.removeAttribute('aria-current')
    this.current = current.link
    this.current.setAttribute('aria-current', 'location')
  }
}
