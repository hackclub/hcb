import { Controller } from '@hotwired/stimulus'

// Same key and JSON encoding Alpine's `$persist` used on the old admin tools
// cards, so existing pins survive.
const STORAGE_KEY = '_x_pinned_cards'
const CHANGED_EVENT = 'admin-pins:changed'
// Mirrors the pins so the server renders them into the page, rather than
// the page loading them after it shows.
const COOKIE_NAME = 'admin_pins'

// Old admin tools cards whose sidebar link has a different name.
const RENAMED_IDS = {
  'card-flipper': 'card-feature-flags',
  'card-bank-fees': 'card-hcb-fees',
  'card-common-docs': 'card-common-documents',
  'card-cards': 'card-stripe-cards',
  'card-ledger-audits': 'card-audits',
}

// Admin sidebar links and the admin homepage's tool cards can be pinned, and
// the pinned ones show at the top of the admin homepage. Pins live in
// localStorage as a list of ids, in the order they were pinned.
//
// One instance runs in the sidebar and one on the homepage. Each pin icon
// carries its id, and every instance re-renders when any of them changes the
// pins. The homepage instance loads the pinned cards into `pinnedFrame` from
// `src`.
export default class extends Controller {
  static targets = ['pinnedSection', 'pinnedFrame', 'pin']
  // `rendered` is the pins the server rendered the page with (from the cookie).
  static values = { src: String, rendered: String }

  connect() {
    this.refresh = () => {
      this.pinTargets.forEach(icon => this.renderPin(icon))
      this.loadPinned()
    }
    window.addEventListener(CHANGED_EVENT, this.refresh)
    // Stimulus connects targets before the controller, so the icons rendered
    // already; render them again once renamed ids are migrated.
    this.migrateRenamedIds()
    this.writeCookie(this.pinnedIds)
    this.pinTargets.forEach(icon => this.renderPin(icon))
    // Only load when the server's render is out of date, e.g. the first visit
    // after pins were made without the cookie.
    if (this.renderedValue !== this.pinnedIds.join(',')) this.loadPinned()
  }

  disconnect() {
    window.removeEventListener(CHANGED_EVENT, this.refresh)
  }

  pinTargetConnected(icon) {
    this.renderPin(icon)
  }

  pin({ params: { id } }) {
    const ids = this.pinnedIds
    this.save(
      ids.includes(id) ? ids.filter(pinned => pinned !== id) : [...ids, id]
    )
    window.dispatchEvent(new CustomEvent(CHANGED_EVENT))
  }

  // Pins for cards that no longer exist load nothing, so don't leave the
  // section's heading on its own.
  loaded() {
    this.pinnedSectionTarget.hidden =
      this.pinnedFrameTarget.querySelector('a') == null
  }

  loadPinned() {
    if (!this.hasPinnedFrameTarget) return

    const ids = this.pinnedIds
    if (ids.length == 0) {
      this.pinnedSectionTarget.hidden = true
      this.pinnedFrameTarget.removeAttribute('src')
      this.pinnedFrameTarget.replaceChildren()
      return
    }

    const url = new URL(this.srcValue, window.location.origin)
    ids.forEach(id => url.searchParams.append('ids[]', id))
    this.pinnedSectionTarget.hidden = false
    if (this.pinnedFrameTarget.src === url.toString()) {
      this.pinnedFrameTarget.reload()
    } else {
      this.pinnedFrameTarget.src = url.toString()
    }
  }

  renderPin(icon) {
    const pinned = this.pinnedIds.includes(icon.dataset.adminPinsIdParam)
    icon.setAttribute('color', pinned ? 'orange' : 'var(--muted)')
    icon.style.fill = 'currentColor'
    icon.setAttribute(
      'aria-label',
      pinned ? 'Unpin from the admin homepage' : 'Pin to the admin homepage'
    )
    icon.classList.toggle('opacity-100', pinned)
    icon.classList.toggle('opacity-0', !pinned)
  }

  migrateRenamedIds() {
    const ids = this.pinnedIds
    if (!ids.some(id => id in RENAMED_IDS)) return
    this.save([...new Set(ids.map(id => RENAMED_IDS[id] || id))])
  }

  save(ids) {
    localStorage.setItem(STORAGE_KEY, JSON.stringify(ids.map(id => ({ id }))))
    this.writeCookie(ids)
  }

  writeCookie(ids) {
    document.cookie = `${COOKIE_NAME}=${encodeURIComponent(ids.join(','))}; path=/; max-age=31536000; SameSite=Lax`
  }

  get pinnedIds() {
    const stored = localStorage.getItem(STORAGE_KEY)
    return stored === null ? [] : JSON.parse(stored).map(({ id }) => id)
  }
}
