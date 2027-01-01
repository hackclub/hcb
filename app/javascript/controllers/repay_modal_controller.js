import { Controller } from '@hotwired/stimulus'
import { closeModal, openModal } from '../modal'

export default class extends Controller {
  static targets = ['chooser', 'personal', 'title', 'personalOption']
  static values = {
    defaultStep: { type: String, default: 'chooser' },
    chooserTitle: { type: String, default: 'Repay this transaction' },
    personalTitle: { type: String, default: 'Pay back personally' },
  }

  reset(event) {
    const trigger = event?.detail?.trigger
    const active = document.activeElement
    this.returnTarget =
      active && active !== document.body && !this.element.contains(active)
        ? active
        : trigger || null
    this.showStep(this.defaultStepValue, { focus: false })
  }

  choosePersonal() {
    this.showStep('personal', { focus: true })
  }

  showChooser() {
    this.showStep('chooser', { focus: true })
  }

  openLinkedModal(event) {
    const targetId = event.params.targetId
    if (!targetId) return

    const returnTarget = this.returnTarget
    closeModal(this.element)
    openModal(targetId, returnTarget)
  }

  showStep(step, { focus = false } = {}) {
    const isPersonal = step === 'personal'

    if (this.hasChooserTarget) this.chooserTarget.hidden = isPersonal
    if (this.hasPersonalTarget) this.personalTarget.hidden = !isPersonal
    if (this.hasTitleTarget) {
      this.titleTarget.textContent = isPersonal
        ? this.personalTitleValue
        : this.chooserTitleValue
    }

    if (!focus) return

    if (isPersonal && this.hasTitleTarget) {
      this.titleTarget.focus()
    } else if (!isPersonal && this.hasPersonalOptionTarget) {
      this.personalOptionTarget.focus()
    }
  }
}
