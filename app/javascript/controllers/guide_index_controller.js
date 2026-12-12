import { Controller } from '@hotwired/stimulus'

// Highlight the section crossing the sticky index as the reader scrolls.
export default class extends Controller {
  connect() {
    this.sections = Array.from(this.element.querySelectorAll('a'), link => ({
      link,
      heading: document.querySelector(link.hash + ' h2'),
    }))
    this.update()
  }

  update() {
    if (!this.element.offsetWidth) return

    const threshold = this.element.getBoundingClientRect().top + 64
    const current =
      this.sections.findLast(
        ({ heading }) => heading.getBoundingClientRect().top <= threshold
      ) || this.sections[0]

    if (this.current === current.link) return
    this.current?.removeAttribute('aria-current')
    this.current = current.link
    this.current.setAttribute('aria-current', 'location')
  }
}
