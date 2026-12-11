import { Controller } from '@hotwired/stimulus'

// Marks the upload button busy for the life of the request, so it can't be
// fired twice while the file is on its way up.
//
// In a receipts gallery, with a `placeholder` template, it instead adds a
// placeholder card per file (named, sized, "Uploading…") ahead of the form.
// The response replaces the form, which disconnects this controller and
// removes the placeholders. If the upload or request fails without that, it
// resets itself so the user can try again.
export default class extends Controller {
  static targets = ['placeholder']
  static values = {
    button: String,
    text: { type: String, default: 'Uploading...' },
    icon: String,
  }

  connect() {
    this.reset = this.reset.bind(this)
    this.submitEnd = this.submitEnd.bind(this)
    this.element.addEventListener('direct-upload:error', this.reset)
    this.element.addEventListener('turbo:submit-end', this.submitEnd)
  }

  disconnect() {
    this.element.removeEventListener('direct-upload:error', this.reset)
    this.element.removeEventListener('turbo:submit-end', this.submitEnd)
    this.placeholders?.forEach(el => el.remove())
  }

  // A successful response replaces the form; anything else leaves it busy
  submitEnd(event) {
    if (!event.detail?.success) this.reset()
  }

  reset() {
    this.placeholders?.forEach(el => el.remove())
    this.placeholders = null

    const button = this.element.querySelector(`#${this.buttonValue}`)
    if (!button) return
    button.removeAttribute('aria-disabled')
    button.removeAttribute('disabled')
    button.classList.remove('is-busy')
    this.originalText?.forEach(([el, text]) => (el.textContent = text))
    this.originalText = null
  }

  start() {
    const button = this.element.querySelector(`#${this.buttonValue}`)
    if (!button) return

    if (this.showPlaceholders()) {
      button.setAttribute('aria-disabled', 'true')
      button.classList.add('is-busy')
      return
    }

    // A button with several text parts marks the one to replace
    const labels = button.querySelectorAll('[data-uploading-label]')
    const replaced = [
      ...(labels.length ? labels : button.querySelectorAll('span')),
    ]
    const icons = this.hasIconValue ? [...button.querySelectorAll('b')] : []
    // Direct uploads submit twice; keep the text from before the first
    this.originalText ??= [...replaced, ...icons].map(el => [
      el,
      el.textContent,
    ])
    replaced.forEach(el => (el.textContent = this.textValue))
    icons.forEach(el => (el.textContent = this.iconValue))
    button.setAttribute('disabled', 'disabled')
  }

  showPlaceholders() {
    // Direct uploads submit twice (once to upload, once to send the form)
    if (this.placeholders) return true
    if (!this.hasPlaceholderTarget) return false
    const uploader = this.element.closest('.receipts-gallery > *')
    const files = [
      ...(this.element.querySelector('input[type=file]')?.files ?? []),
    ]
    if (!uploader || !files.length) return false

    this.placeholders = files.map(file => {
      const card =
        this.placeholderTarget.content.firstElementChild.cloneNode(true)
      const name = card.querySelector('[data-field=name]')
      name.textContent = file.name
      name.title = file.name
      name.dataset.middleTruncateTextValue = file.name
      card.querySelector('[data-field=size]').textContent = humanSize(file.size)
      uploader.before(card)
      return card
    })
    return true
  }
}

// Like Rails' number_to_human_size: "709 KB", "11.5 MB"
function humanSize(bytes) {
  const units = ['Bytes', 'KB', 'MB', 'GB']
  let size = bytes
  let unit = 0
  while (size >= 1024 && unit < units.length - 1) {
    size /= 1024
    unit++
  }
  const rounded = unit === 0 ? size : Number(size.toPrecision(3))
  return `${rounded} ${units[unit]}`
}
