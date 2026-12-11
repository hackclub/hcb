import { Controller } from '@hotwired/stimulus'

// Drags the whole receipt card (not just its image) onto a transaction.
// file_drop_controller reads the receipt id from an <img data-receipt-id> in the dropped HTML.
export default class extends Controller {
  static values = { id: String }

  start(e) {
    const rect = this.element.getBoundingClientRect()
    e.dataTransfer.setDragImage(
      this.element,
      e.clientX - rect.left,
      e.clientY - rect.top
    )
    e.dataTransfer.setData(
      'text/html',
      `<img data-receipt-id="${this.idValue}">`
    )
  }
}
