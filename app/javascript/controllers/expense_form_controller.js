import { Controller } from '@hotwired/stimulus'
import { addLayer, removeLayer } from '../layers'

export default class extends Controller {
  static targets = [
    'field',
    'button',
    'form',
    'move',
    'memo',
    'memoField',
    'card',
    'lightbox',
  ]
  static values = {
    enabled: { type: Boolean, default: false },
    locked: { type: Boolean, default: false },
    memo: { type: String, default: 'Untitled expense' },
  }

  connect() {
    for (const field of this.fieldTargets) {
      if (field.nodeName != 'SELECT')
        field.addEventListener('dblclick', () => this.edit())
    }
    this.#fields()

    // A live refresh of the report morphs in the server's HTML, which drops
    // the tooltips and can change whether this expense is locked
    this.morphed = () => this.#fields()
    document.addEventListener('turbo:morph', this.morphed)

    // The server renders the expense closed, so leave one that's open for
    // editing alone, along with whatever's been typed into it
    this.beforeMorph = e => {
      if (e.target == this.element && this.enabledValue) e.preventDefault()
    }
    this.element.addEventListener(
      'turbo:before-morph-element',
      this.beforeMorph
    )

    // we don't render the button if the report is reimbursed
    if (this.hasButtonTarget) {
      this.buttonTarget.addEventListener('click', e => {
        e.preventDefault()
        if (this.enabledValue) {
          this.formTarget.requestSubmit()
        } else {
          this.edit(e)
        }
      })
    }

    this.#buttons()
    this.#label()
    this.#memo()
    this.#memoInput()
    this.#card()
    this.#move()
    this.#lightbox()
  }

  disconnect() {
    removeLayer(this)
    document.removeEventListener('turbo:morph', this.morphed)
    this.element.removeEventListener(
      'turbo:before-morph-element',
      this.beforeMorph
    )
  }

  // Escape cancels the edit, once nothing opened over it is left
  enabledValueChanged(enabled) {
    if (enabled)
      addLayer(this, () => {
        this.formTarget.reset()
        this.close()
      })
    else removeLayer(this)
  }

  close(e) {
    if (this.lockedValue) return
    this.enabledValue = false

    this.#buttons()
    this.#label()
    this.#memo()
    this.#card()
    this.#move()
    this.#lightbox()

    this.#fields()

    if (e) {
      e.target?.focus()
    }
  }

  edit(e) {
    if (this.enabledValue || this.lockedValue) return
    this.enabledValue = true

    this.#memo()
    this.#buttons()
    this.#label()
    this.#card()
    this.#move()
    this.#lightbox()

    this.#fields()

    if (e) {
      e.target?.focus()
    }
  }

  #memoInput() {
    if (this.enabledValue) {
      // this.memoFieldTarget.focus()
    }
  }

  #buttons() {
    if (!this.hasButtonTarget) {
      return
    }
    if (!this.lockedValue) {
      this.buttonTarget.querySelector('[aria-label=checkmark]').style.display =
        this.enabledValue ? 'block' : 'none'
      this.buttonTarget.querySelector('[aria-label=edit]').style.display = this
        .enabledValue
        ? 'none'
        : 'block'
    }
  }

  #card() {
    if (this.enabledValue && !this.lockedValue) {
      this.cardTarget.classList.add('b--warning')
    } else {
      this.cardTarget.classList.remove('b--warning')
    }
  }

  #label() {
    if (!this.lockedValue && this.hasButtonTarget) {
      this.buttonTarget.ariaLabel =
        this.enabledValue && !this.lockedValue
          ? 'Save edits'
          : 'Edit this expense'
    }
  }

  #move() {
    if (this.enabledValue && !this.lockedValue) {
      this.moveTarget.style.display = 'none'
    }
  }

  #memo() {
    this.memoTarget.innerText =
      this.enabledValue && !this.lockedValue
        ? `Unsaved changes`
        : this.memoValue
    if (this.enabledValue && !this.lockedValue) {
      this.memoTarget.classList.add('warning')
      this.memoTarget.classList.remove('muted')
    } else {
      this.memoTarget.classList.remove('warning')
      // this.memoTarget.classList.add('muted')
    }
  }

  // The server renders the fields read-only too, so a morph can't leave them
  // editable
  #fields() {
    const editable = this.enabledValue && !this.lockedValue
    for (const field of this.fieldTargets) {
      if (field.nodeName == 'SELECT') {
        field.disabled = !editable
      } else {
        field.readOnly = !editable
        if (editable) this.#removeTooltip(field)
        else this.#addTooltip(field, 'Double-click to edit...')
      }
    }
  }

  #hasTooltip(field) {
    return field.parentNode.dataset.expenseFormTooltip !== undefined
  }

  #addTooltip(field, label) {
    if (!label || this.lockedValue || this.enabledValue) return
    if (this.#hasTooltip(field)) return

    const fieldWrapper = document.createElement('div')
    field.parentNode.insertBefore(fieldWrapper, field)
    fieldWrapper.appendChild(field)
    fieldWrapper.dataset.expenseFormTooltip = ''
    fieldWrapper.classList.add('tooltipped', 'tooltipped--n')
    fieldWrapper.setAttribute('aria-label', label)

    window.attachTooltipListener()
  }

  #removeTooltip(field) {
    if (!this.#hasTooltip(field)) return
    const fieldWrapper = field.parentNode
    fieldWrapper.parentNode.insertBefore(field, fieldWrapper)
    fieldWrapper.remove()
  }

  #lightbox() {
    if (this.enabledValue && !this.lockedValue) {
      this.lightboxTarget.style.display = 'block'
      this.cardTarget.style.position = 'relative'
      this.cardTarget.style.zIndex = '11'
      this.lightboxTarget.addEventListener('click', e => {
        e.preventDefault()
        this.formTarget.requestSubmit()
      })
    } else {
      this.lightboxTarget.style.display = 'none'
      this.cardTarget.style.position = 'relative'
      this.cardTarget.style.zIndex = 'auto'
    }
  }
}
