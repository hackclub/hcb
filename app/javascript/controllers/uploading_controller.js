import { Controller } from '@hotwired/stimulus'

// Marks the upload button busy for the life of the request, so it can't be
// fired twice while the file is on its way up.
//
// With a `placeholder` template, it instead adds a placeholder card per file
// (named, sized, "Uploading…"): ahead of the form in a receipts gallery, or at
// the top of the `list` element (by id) when the form sits apart from its
// receipts, as in the Receipt Bin.
// The response replaces the form, which disconnects this controller and
// removes the placeholders. If the upload or request fails without that, it
// resets itself so the user can try again.
//
// While busy, it keeps Turbo's morphing (page refreshes) away from the form
// and the placeholders. The form is flagged `data-uploading-busy`, so a copy
// restored from Turbo's page cache, with no upload behind it, gets reset too.
export default class extends Controller {
  static targets = ['placeholder']
  static values = {
    button: String,
    list: String,
    text: { type: String, default: 'Uploading...' },
    icon: String,
  }

  connect() {
    this.reset = this.reset.bind(this)
    this.submitEnd = this.submitEnd.bind(this)
    this.beforeMorph = this.beforeMorph.bind(this)
    this.element.addEventListener('direct-upload:error', this.reset)
    this.element.addEventListener('turbo:submit-end', this.submitEnd)
    document.addEventListener('turbo:before-morph-element', this.beforeMorph)

    // Left over from a cached snapshot of a page that was mid-upload
    if (this.element.hasAttribute('data-uploading-busy')) {
      const home = this.list ?? this.gallery
      home
        ?.querySelectorAll(':scope > [data-uploading-placeholder]')
        .forEach(el => el.remove())
      // Active Storage's own mid-upload flag; left on, it cancels every submit
      this.element.removeAttribute('data-direct-uploads-processing')
      this.reset()
    }
  }

  disconnect() {
    this.element.removeEventListener('direct-upload:error', this.reset)
    this.element.removeEventListener('turbo:submit-end', this.submitEnd)
    document.removeEventListener('turbo:before-morph-element', this.beforeMorph)
    this.placeholders?.forEach(el => el.remove())
  }

  get uploader() {
    return this.element.closest('.receipts-gallery > *')
  }

  get gallery() {
    return this.uploader?.parentElement
  }

  get list() {
    return this.hasListValue ? document.getElementById(this.listValue) : null
  }

  get busy() {
    return this.element.hasAttribute('data-uploading-busy')
  }

  // A morph mid-upload would strip the busy state and drop the placeholders
  beforeMorph(event) {
    if (!this.busy) return
    if (
      event.target === this.element ||
      this.placeholders?.includes(event.target)
    ) {
      event.preventDefault()
    }
  }

  // A successful response replaces the form; anything else leaves it busy
  submitEnd(event) {
    if (!event.detail?.success) this.reset()
  }

  reset() {
    this.placeholders?.forEach(el => el.remove())
    this.placeholders = null
    this.element.removeAttribute('data-uploading-busy')
    this.resetFileInputs()

    const button = this.element.querySelector(`#${this.buttonValue}`)
    if (!button) return
    button.removeAttribute('aria-disabled')
    button.removeAttribute('disabled')
    button.classList.remove('is-busy')
    this.originalText?.forEach(([el, text]) => (el.textContent = text))
    this.originalText = null
  }

  // After a direct upload, Active Storage leaves the file input disabled and
  // the uploaded blob's signed id in a hidden input beside it. Undo both, or
  // the form can't pick a file again and would resend the old one.
  resetFileInputs() {
    this.element.querySelectorAll('input[type=file]').forEach(input => {
      const signedIds = [
        ...this.element.querySelectorAll('input[type=hidden]'),
      ].filter(hidden => hidden.name === input.name)
      signedIds.forEach(hidden => hidden.remove())
      // Only when Active Storage disabled it; leave a server-disabled input be
      if (signedIds.length) input.disabled = false
      input.value = ''
    })
  }

  start() {
    const button = this.element.querySelector(`#${this.buttonValue}`)
    if (!button) return
    this.element.setAttribute('data-uploading-busy', '')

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
    const list = this.list
    const uploader = this.uploader
    const files = [
      ...(this.element.querySelector('input[type=file]')?.files ?? []),
    ]
    if ((!list && !uploader) || !files.length) return false

    this.placeholders = files.map(file => {
      const card =
        this.placeholderTarget.content.firstElementChild.cloneNode(true)
      card.dataset.uploadingPlaceholder = ''
      const name = card.querySelector('[data-field=name]')
      name.textContent = file.name
      name.title = file.name
      name.dataset.middleTruncateTextValue = file.name
      card.querySelector('[data-field=size]').textContent = humanSize(file.size)
      // Each goes on top, the order the response adds the real cards in
      if (list) list.prepend(card)
      else uploader.before(card)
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
