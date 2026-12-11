import { Controller } from '@hotwired/stimulus'

// Same key and JSON encoding Alpine's `$persist` used, so existing pins survive.
const STORAGE_KEY = '_x_pinned_cards'

// Admin tool cards can be pinned from the admin tools page, and the pinned ones
// show on the admin homepage. Pins live in localStorage as a list of card ids,
// in the order they were pinned.
//
// On the admin tools page this controller only toggles pins. On the admin
// homepage it loads the pinned cards into `pinnedFrame` from `src`, and
// unpinning a card there takes it off the page.
export default class extends Controller {
  static targets = ['pinnedSection', 'pinnedFrame', 'pinnedGrid', 'pin']
  static values = { src: String }

  connect() {
    if (!this.hasPinnedFrameTarget || this.pinnedIds.length == 0) return

    const url = new URL(this.srcValue, window.location.origin)
    this.pinnedIds.forEach(id => url.searchParams.append('ids[]', id))
    this.pinnedFrameTarget.src = url.toString()
    this.pinnedSectionTarget.hidden = false
  }

  // Pins for cards that no longer exist load nothing, so don't leave the
  // section's heading on its own.
  loaded() {
    this.pinnedSectionTarget.hidden = this.pinTargets.length == 0
  }

  pinTargetConnected(icon) {
    this.renderPin(icon)
  }

  pin({ currentTarget }) {
    const card = currentTarget.closest('a').parentElement
    const pinned = this.pinnedCards
    const index = pinned.findIndex(({ id }) => id === card.id)

    if (index >= 0) pinned.splice(index, 1)
    else pinned.push({ id: card.id })
    localStorage.setItem(STORAGE_KEY, JSON.stringify(pinned))

    if (this.hasPinnedGridTarget && this.pinnedGridTarget.contains(card)) {
      card.remove()
      if (this.pinnedIds.length == 0) this.pinnedSectionTarget.hidden = true
    } else {
      this.renderPin(currentTarget)
    }
  }

  renderPin(icon) {
    const pinned = this.pinnedIds.includes(icon.closest('a').parentElement.id)
    icon.setAttribute('color', pinned ? 'orange' : 'var(--muted)')
    icon.classList.toggle('opacity-100', pinned)
    icon.classList.toggle('opacity-0', !pinned)
  }

  get pinnedCards() {
    const stored = localStorage.getItem(STORAGE_KEY)
    return stored === null ? [] : JSON.parse(stored)
  }

  get pinnedIds() {
    return this.pinnedCards.map(({ id }) => id)
  }
}
