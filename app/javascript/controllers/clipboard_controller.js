import { Controller } from '@hotwired/stimulus'
import swal from '../common/swal'

export default class extends Controller {
  // `label`: the part of the button to swap for the confirm text, where
  // replacing the whole button would drop its icon.
  static targets = ['label']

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

  copy(e) {
    navigator.clipboard.writeText(this.textValue)

    const button = e.currentTarget

    if (button.hasAttribute('aria-label')) {
      flash(ariaLabels, button, 'Copied!', 1000, {
        read: () => button.getAttribute('aria-label'),
        write: label => button.setAttribute('aria-label', label),
      })
    }

    if (this.hasConfirmTextValue) {
      const label = this.hasLabelTarget ? this.labelTarget : button

      flash(texts, label, this.confirmTextValue, 1500, {
        read: () => label.innerText,
        write: text => (label.innerText = text),
      })
    }
  }
}

// What each one said before it was copied, and the timer that puts it back
const ariaLabels = new WeakMap()
const texts = new WeakMap()

// Shows `value` for a moment, then what was there before. Pressed again while
// it's still showing, what's put back is the original, not the confirmation.
function flash(pending, element, value, duration, { read, write }) {
  const { original = read(), timeout } = pending.get(element) ?? {}
  clearTimeout(timeout)
  write(value)
  pending.set(element, {
    original,
    timeout: setTimeout(() => {
      pending.delete(element)
      write(original)
    }, duration),
  })
}
