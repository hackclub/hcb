import { Controller } from '@hotwired/stimulus'

// A wide admin table scrolls sideways inside `.table-scroll`, whose scrollbar
// sits at the bottom of the table. On a long table that means you couldn't
// see it until you'd scrolled the page all the way down. This gives each
// `.table-scroll` in the element a copy of its scrollbar (`.table-scrollbar`)
// that sticks to the bottom of the viewport, just above the table's sticky
// footer, and hides the original. Scrolling either one scrolls the other.
//
// It finds tables itself, including ones that arrive later (Turbo frames and
// streams), so admin views don't need any markup for it.
export default class extends Controller {
  connect() {
    this.tables = new Map()
    this.resizeObserver = new ResizeObserver(entries => {
      for (const { target } of entries) {
        const scroller =
          target.closest('.table-scroll') || this.footerOwner(target)
        if (scroller) this.update(scroller)
      }
    })
    this.mutationObserver = new MutationObserver(() => this.scheduleScan())
    this.mutationObserver.observe(this.element, {
      childList: true,
      subtree: true,
    })
    this.scan()
  }

  disconnect() {
    cancelAnimationFrame(this.scanFrame)
    this.mutationObserver.disconnect()
    this.resizeObserver.disconnect()
    for (const scroller of this.tables.keys()) this.teardown(scroller)
  }

  scheduleScan() {
    cancelAnimationFrame(this.scanFrame)
    this.scanFrame = requestAnimationFrame(() => this.scan())
  }

  scan() {
    for (const scroller of this.tables.keys()) {
      if (!this.element.contains(scroller)) this.teardown(scroller)
    }
    for (const scroller of this.element.querySelectorAll('.table-scroll')) {
      if (!this.tables.has(scroller)) this.setup(scroller)
    }
  }

  setup(scroller) {
    const bar = document.createElement('div')
    bar.className = 'table-scrollbar'
    bar.hidden = true
    // Kept out of Turbo's snapshot, or Back restores a dead copy next to the new one.
    bar.dataset.turboTemporary = ''
    // Pointer and touch users get a scrollbar; keyboard and screen reader
    // users already scroll the table itself.
    bar.setAttribute('aria-hidden', 'true')
    bar.tabIndex = -1
    const track = document.createElement('div')
    track.className = 'table-scrollbar__track'
    bar.append(track)
    scroller.after(bar)
    scroller.classList.add('table-scroll--sticky-scrollbar')

    const footer = this.footerFor(scroller)
    const table = { bar, track, footer }
    table.onScroll = () => this.sync(scroller, bar)
    table.onBarScroll = () => this.sync(bar, scroller)
    scroller.addEventListener('scroll', table.onScroll, { passive: true })
    bar.addEventListener('scroll', table.onBarScroll, { passive: true })
    this.tables.set(scroller, table)

    this.resizeObserver.observe(scroller)
    if (scroller.firstElementChild) {
      this.resizeObserver.observe(scroller.firstElementChild)
    }
    if (footer) this.resizeObserver.observe(footer)
    this.update(scroller)
  }

  teardown(scroller) {
    const table = this.tables.get(scroller)
    if (!table) return
    scroller.removeEventListener('scroll', table.onScroll)
    table.bar.removeEventListener('scroll', table.onBarScroll)
    this.resizeObserver.unobserve(scroller)
    if (scroller.firstElementChild) {
      this.resizeObserver.unobserve(scroller.firstElementChild)
    }
    if (table.footer) this.resizeObserver.unobserve(table.footer)
    scroller.classList.remove('table-scroll--sticky-scrollbar')
    table.bar.remove()
    this.tables.delete(scroller)
  }

  // Sizes the copy to the table and shows it only while the table overflows.
  update(scroller) {
    const table = this.tables.get(scroller)
    if (!table) return
    const { bar, track, footer } = table
    const overflows = scroller.scrollWidth > scroller.clientWidth + 1
    bar.hidden = !overflows
    if (!overflows) return
    track.style.width = `${scroller.scrollWidth}px`
    // Sticks just above the footer, which itself sticks to the viewport's
    // bottom edge.
    bar.style.setProperty(
      '--table-scrollbar-offset',
      `${footer ? footer.offsetHeight : 0}px`
    )
    this.sync(scroller, bar)
  }

  // Setting the same scrollLeft back doesn't fire another scroll event, so
  // the two never ping-pong.
  sync(from, to) {
    if (to.scrollLeft !== from.scrollLeft) to.scrollLeft = from.scrollLeft
  }

  // The `.table-footer` right after the table in the same `.table-container`.
  footerFor(scroller) {
    const container = scroller.closest('.table-container')
    if (!container || scroller.parentElement !== container) return null
    return container.querySelector(':scope > .table-footer')
  }

  footerOwner(footer) {
    for (const [scroller, table] of this.tables) {
      if (table.footer === footer) return scroller
    }
    return null
  }
}
