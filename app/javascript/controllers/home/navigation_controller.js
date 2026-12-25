import { Controller } from '@hotwired/stimulus'

export default class extends Controller {
  connect() {
    const activePage = this.element.querySelector('[aria-current="page"]')
    if (activePage) {
      revealLink(activePage)
      return
    }
    this.stop = trackSections(this.element)
    this.reveal()
  }

  openEligibility(event) {
    const details = document.getElementById('who-can-apply')
    if (details && event.target.closest('a[href="#who-can-apply"]')) {
      details.open = true
    }
  }

  reveal() {
    const details = document.getElementById('who-can-apply')
    if (details && location.hash === '#who-can-apply') {
      details.open = true
      details.scrollIntoView({ block: 'start' })
    }
  }

  disconnect() {
    this.stop?.()
  }
}

// Move only the horizontal link strip, keeping the page at its scroll position.
function revealLink(link) {
  const strip = link.closest('.hcb-sub-links')
  if (strip.scrollWidth <= strip.clientWidth) return

  const { left, right } = link.getBoundingClientRect()
  const bounds = strip.getBoundingClientRect()
  if (left < bounds.left || right > bounds.right) {
    strip.scrollLeft += (left + right - bounds.left - bounds.right) / 2
  }
}

// Track the section under a one-pixel band just below the sticky navigation.
function trackSections(nav) {
  const links = nav.querySelectorAll('.hcb-sub-links a[href^="#"]')
  const sections = new Map()
  for (const link of links) {
    const section = document.getElementById(link.hash.slice(1))
    if (section) sections.set(section, link)
  }
  let observer
  function watch() {
    observer?.disconnect()
    const inset = parseFloat(getComputedStyle(nav).top) + nav.offsetHeight
    const y = Math.min(
      innerHeight - 2,
      Math.round(inset + (innerHeight - inset) * 0.22)
    )
    const visible = new Set()
    observer = new IntersectionObserver(
      entries => {
        for (const entry of entries) {
          if (entry.isIntersecting) visible.add(entry.target)
          else visible.delete(entry.target)
        }
        const current = Array.from(sections.keys())
          .reverse()
          .find(section => visible.has(section))
        if (current) revealLink(sections.get(current))
        for (const [section, link] of sections) {
          if (section === current) link.setAttribute('aria-current', 'location')
          else link.removeAttribute('aria-current')
        }
      },
      { rootMargin: '-' + y + 'px 0px -' + (innerHeight - y - 1) + 'px 0px' }
    )
    for (const section of sections.keys()) observer.observe(section)
  }
  const resize = new ResizeObserver(watch)
  resize.observe(nav)
  window.addEventListener('resize', watch)
  return () => {
    observer?.disconnect()
    resize.disconnect()
    window.removeEventListener('resize', watch)
  }
}
