import { Controller } from '@hotwired/stimulus'
import swal from '../common/swal'

export default class extends Controller {
  // `label`: the part of the button to swap for the confirm text, where
  // replacing the whole button would drop its icon.
  // A readonly source lets people copy by hand if the browser denies access.
  static targets = ['label', 'source', 'error']

  static values = {
    text: String,
    confirmText: String,
    shareText: String,
  }

  // Hand the current URL to the OS share sheet, falling back to the clipboard on
  // browsers without one.
  share(e) {
    e.preventDefault()

    try {
      navigator.share({ text: this.shareTextValue, url: window.location.href })
    } catch {
      navigator.clipboard.writeText(window.location.href)
      swal('Copied!', 'URL copied to clipboard.', 'success')
    }
  }

  async copy(e) {
    const button = e.currentTarget
    const text = this.hasSourceTarget ? this.sourceTarget.value : this.textValue
    if (this.hasErrorTarget) this.errorTarget.hidden = true

    try {
      await navigator.clipboard.writeText(text)
    } catch {
      if (this.hasSourceTarget) {
        this.sourceTarget.focus({ preventScroll: true })
        this.sourceTarget.select()
      }
      if (this.hasErrorTarget) this.errorTarget.hidden = false
      else swal('Could not copy', 'Please copy the text manually.', 'error')
      return
    }

    if (button.hasAttribute('aria-label')) {
      const previousLabel = button.getAttribute('aria-label')

      button.setAttribute('aria-label', 'Copied!')

      setTimeout(() => {
        button.setAttribute('aria-label', previousLabel)
      }, 1000)
    }

    if (this.hasConfirmTextValue) {
      const label = this.hasLabelTarget ? this.labelTarget : button
      const previousText = label.innerText
      if (previousText === this.confirmTextValue) return
      label.innerText = this.confirmTextValue

      setTimeout(() => {
        label.innerText = previousText
      }, 1500)
    }
  }
}
