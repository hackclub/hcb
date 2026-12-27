import { Controller } from '@hotwired/stimulus'
import { Sortable, Plugins, Sensors } from '@shopify/draggable'

// Whenever `distance` is set, Draggable's TouchSensor blocks page scrolling
// from the moment a finger lands on a draggable until it lifts, even if the
// finger moves straight away. That's fine for a drag handle, but on a list
// where the whole card is draggable it would stop the page from scrolling at
// all. This sensor drops `distance` for touch and starts the drag with a long
// press instead: a finger that moves right away scrolls the page, and one
// that holds still picks the card up.
class LongPressTouchSensor extends Sensors.TouchSensor {
  constructor(containers, options) {
    super(containers, {
      ...options,
      distance: 0,
      delay: { ...options.delay, touch: 250 },
    })
  }
}

export default class extends Controller {
  static values = {
    appendTo: String,
    handle: String,
  }

  connect() {
    this.sortable = new Sortable(this.element, {
      draggable: '.draggable',
      handle: this.handleValue,
      mirror: {
        constrainDimensions: true,
        appendTo: this.appendToValue,
      },
      distance: 10,
      plugins: [Plugins.SortAnimation],
      // With a handle (tags, donation tiers), a touch on the handle starts a
      // drag right away and the handle's `touch-action: none` keeps the page
      // still. Without one (the home page event cards), touch drags start
      // with a long press so the cards can still be used to scroll the page.
      sensors: this.hasHandleValue ? [] : [LongPressTouchSensor],
      exclude: this.hasHandleValue ? {} : { sensors: [Sensors.TouchSensor] },
    })

    this.sortable.on('sortable:sorted', e => {
      this.dispatch('sorted', { detail: e })
    })

    this.sortable.on('sortable:stop', e => {
      this.dispatch('stop', { detail: e })
    })
  }

  disconnect() {
    this.sortable.destroy()
  }
}
