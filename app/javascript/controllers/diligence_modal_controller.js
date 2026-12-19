import { Controller } from '@hotwired/stimulus'

export default class extends Controller {
  static targets = ['dialog', 'name', 'email', 'trigger']
  static values = { open: Boolean }

  connect() {
    this.pointerDownOnBackdrop = false
    this.triggerTargets.forEach(trigger => {
      trigger.setAttribute('aria-haspopup', 'dialog')
    })

    if (
      this.openValue &&
      this.hasDialogTarget &&
      typeof this.dialogTarget.showModal === 'function'
    ) {
      if (!this.dialogTarget.open) this.dialogTarget.showModal()
      if (
        this.hasEmailTarget &&
        this.emailTarget.getAttribute('aria-invalid') === 'true'
      ) {
        this.emailTarget.focus()
      } else if (this.hasNameTarget) {
        this.nameTarget.focus()
      }
    }
  }

  open(event) {
    if (
      !this.hasDialogTarget ||
      typeof this.dialogTarget.showModal !== 'function'
    ) {
      return
    }
    if (
      event.metaKey ||
      event.ctrlKey ||
      event.shiftKey ||
      event.altKey ||
      event.button !== 0
    ) {
      return
    }

    event.preventDefault()
    if (!this.dialogTarget.open) this.dialogTarget.showModal()
    if (this.hasNameTarget) this.nameTarget.focus()
  }

  close() {
    if (this.hasDialogTarget && this.dialogTarget.open) {
      this.dialogTarget.close()
    }
  }

  backdropPointerDown(event) {
    this.pointerDownOnBackdrop = event.target === this.dialogTarget
  }

  backdropClick(event) {
    const shouldClose =
      this.pointerDownOnBackdrop && event.target === this.dialogTarget
    this.pointerDownOnBackdrop = false
    if (shouldClose) this.close()
  }
}
