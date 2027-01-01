import { Controller } from '@hotwired/stimulus'

export default class extends Controller {
  connect() {
    const events = new AbortController()
    const { signal } = events
    const q = selector => this.element.querySelector(selector)
    const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)')
    // Use native scrolling so the strip stays swipeable and keyboard accessible.
    const strip = q('.hcb-logo-strip')
    const logos = q('.hcb-logos')
    const copy = logos.cloneNode(true)
    copy.setAttribute('aria-hidden', 'true')
    strip.append(copy)
    const pixelsPerSecond = 35
    let visible = false,
      hovering = false,
      touching = false
    let frame, previous, offset, period, resumeTimer
    let speed = 0,
      paused = false
    const motion = q('.hcb-motion')
    motion.addEventListener(
      'click',
      () => {
        paused = !paused
        motion.setAttribute(
          'aria-label',
          paused ? 'Resume funder logos' : 'Pause funder logos'
        )
        motion
          .querySelector('path')
          .setAttribute(
            'd',
            paused ? 'M3 1v14l11-7z' : 'M3 2h4v12H3zm6 0h4v12H9z'
          )
        syncLogos()
      },
      { signal }
    )
    const mark = logos
      .querySelector('[data-mark="coefficient"]')
      .getBoundingClientRect()
    const row = logos.getBoundingClientRect()
    const start = mark.left - row.left + (mark.width - strip.clientWidth) / 2
    strip.style.scrollSnapType = 'none'
    strip.scrollLeft =
      start < 0 && !reducedMotion.matches ? start + row.width : start
    function advanceLogos(time) {
      const elapsed = Math.min(time - (previous ?? time), 64)
      previous = time
      speed = Math.max(
        0,
        Math.min(1, speed + ((hovering ? -1 : 1) * elapsed) / 350)
      )
      if (!speed && hovering) return
      offset =
        (offset +
          (elapsed * speed * speed * (3 - 2 * speed) * pixelsPerSecond) /
            1000) %
        period
      strip.scrollLeft = offset
      frame = requestAnimationFrame(advanceLogos)
    }
    function syncLogos() {
      cancelAnimationFrame(frame)
      copy.hidden = reducedMotion.matches
      if (
        !visible ||
        reducedMotion.matches ||
        paused ||
        touching ||
        strip.matches(':focus-visible')
      ) {
        speed = 0
        return
      }
      period = logos.getBoundingClientRect().width
      if (!period) return
      offset = strip.scrollLeft
      previous = null
      frame = requestAnimationFrame(advanceLogos)
    }
    const viewport = new IntersectionObserver(([entry]) => {
      visible = entry.isIntersecting
      syncLogos()
    })
    viewport.observe(strip)
    const resize = new ResizeObserver(syncLogos)
    resize.observe(logos)
    reducedMotion.addEventListener('change', syncLogos, { signal })
    strip.addEventListener(
      'pointerenter',
      e => {
        if (e.pointerType === 'mouse') {
          hovering = true
          syncLogos()
        }
      },
      { signal }
    )
    strip.addEventListener(
      'pointerleave',
      e => {
        if (e.pointerType === 'mouse') {
          hovering = false
          syncLogos()
        }
      },
      { signal }
    )
    strip.addEventListener(
      'touchstart',
      () => {
        clearTimeout(resumeTimer)
        touching = true
        syncLogos()
      },
      { passive: true, signal }
    )
    function resumeAfterSwipe() {
      clearTimeout(resumeTimer)
      resumeTimer = setTimeout(() => {
        touching = false
        syncLogos()
      }, 2500)
    }
    strip.addEventListener('touchend', resumeAfterSwipe, { signal })
    strip.addEventListener('touchcancel', resumeAfterSwipe, { signal })
    strip.addEventListener('focus', syncLogos, { signal })
    strip.addEventListener('blur', syncLogos, { signal })

    this.stop = () => {
      clearTimeout(resumeTimer)
      cancelAnimationFrame(frame)
      viewport.disconnect()
      resize.disconnect()
      events.abort()
      copy.remove()
    }
  }

  disconnect() {
    this.stop()
  }
}
