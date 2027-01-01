import { Controller } from '@hotwired/stimulus'
import { Turbo } from '@hotwired/turbo-rails'

// Ledger::Item#broadcast_to_ledgers names the item that changed. Every ledger
// table on the page hears it, and the table's own request decides whether the
// item is on it.
Turbo.StreamActions.refresh_ledger_items = function () {
  document.dispatchEvent(
    new CustomEvent('ledger-stream:changed', {
      detail: { item: this.getAttribute('item') },
    })
  )
}

// Keeps a ledger table's rows current (see ledgers/_ledger). A row can't be
// rendered once for everyone, because who may drop a receipt on it, whether its
// amount is redacted and which comments it counts depend on the viewer. So the
// table fetches again the request that rendered it and takes from the response
// the rows that joined, left or moved, and the changed items' rows, morphed in
// place. Every other row is left alone, so an open tag menu or a memo being
// renamed on another row survives.
export default class extends Controller {
  static values = { url: String, frame: String }

  connect() {
    this.changed = new Set()
  }

  disconnect() {
    clearTimeout(this.timer)
    this.request?.abort()
    document.removeEventListener('visibilitychange', this.refreshWhenVisible)
  }

  queue({ detail: { item } }) {
    this.changed.add(item)
    this.#schedule()
  }

  // One fetch for a burst. An item mapped onto a ledger is broadcast for the
  // mapping and again when it refreshes, and an import maps many at once.
  #schedule() {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.#refresh(), 500)
  }

  refreshWhenVisible = () => {
    if (document.hidden) return

    document.removeEventListener('visibilitychange', this.refreshWhenVisible)
    this.#refresh()
  }

  async #refresh() {
    // A background tab catches up once, when it's next looked at
    if (document.hidden) {
      document.addEventListener('visibilitychange', this.refreshWhenVisible)
      return
    }

    // What changes during a fetch is fetched again once it's done
    if (this.request) return

    const changed = this.changed
    this.changed = new Set()
    this.request = new AbortController()

    try {
      // Sent as it was the first time: a frame request renders differently
      // (the card popover has no layout at all)
      const headers = { Accept: 'text/html, application/xhtml+xml' }
      if (this.frameValue) headers['Turbo-Frame'] = this.frameValue

      const response = await fetch(this.urlValue, {
        headers,
        signal: this.request.signal,
      })
      if (!response.ok) return

      const html = await response.text()
      const fresh = new DOMParser()
        .parseFromString(html, 'text/html')
        .getElementById(this.element.id)

      // Signed out since, or the page no longer shows this ledger
      if (fresh) this.#apply(fresh, changed)
    } catch (error) {
      if (error.name !== 'AbortError') throw error
    } finally {
      this.request = null
      if (this.changed.size > 0 && this.element.isConnected) this.#schedule()
    }
  }

  #apply(fresh, changed) {
    const tbody = this.element.querySelector('tbody')
    const freshTbody = fresh.querySelector('tbody')

    // Between the blankslate and a table there are no rows to match up
    if (!tbody || !freshTbody) {
      Turbo.morphChildren(this.element, fresh)
      return
    }

    const rows = new Map()
    for (const row of tbody.querySelectorAll(':scope > [data-ledger-row]')) {
      rows.set(row.dataset.ledgerRow, row)
    }

    let previous = null
    for (const freshRow of freshTbody.querySelectorAll(
      ':scope > [data-ledger-row]'
    )) {
      const key = freshRow.dataset.ledgerRow
      let row = rows.get(key)

      if (row) {
        rows.delete(key)

        // The pending fee follows the revenue around it, so it's always redrawn
        if (changed.has(key) || key === 'pending_fee') {
          Turbo.morphElements(row, freshRow)
        } else {
          this.#syncRunningBalance(row, freshRow)
        }
      } else {
        row = document.importNode(freshRow, true)
      }

      // In the response's order: a settled item moves to its settlement date
      const next = previous
        ? previous.nextElementSibling
        : tbody.firstElementChild
      if (row !== next) tbody.insertBefore(row, next)
      previous = row
    }

    // Moved to another ledger, no longer matching the filters, or pushed onto
    // the next page
    for (const row of rows.values()) row.remove()
  }

  // A changed amount changes the balance after every later item, though those
  // items are unchanged
  #syncRunningBalance(row, freshRow) {
    const cell = row.querySelector('[data-running-balance]')
    const freshCell = freshRow.querySelector('[data-running-balance]')

    if (cell && freshCell && cell.innerHTML !== freshCell.innerHTML) {
      cell.innerHTML = freshCell.innerHTML
    }
  }
}
