import { Controller } from '@hotwired/stimulus'
import submitForm from '../common/submitForm'
import { appsignal } from '../appsignal'

let dropzone

function extractId(dataTransfer) {
  let receiptId

  try {
    const html = dataTransfer.getData('text/html')

    const parser = new DOMParser()
    const doc = parser.parseFromString(html, 'text/html')
    const imgTag = doc.querySelector('img')

    receiptId = imgTag.getAttribute('data-receipt-id')
  } catch (err) {
    console.error(err)
  }

  if (!receiptId) {
    try {
      const uri = dataTransfer.getData('text/uri-list')
      const { pathname } = new URL(uri)

      const linkElement = document.querySelector(
        `a[href~="${pathname}"]:has(img)`
      )
      const imageElement = linkElement.querySelector('img')

      receiptId = imageElement.getAttribute('data-receipt-id')
    } catch (err) {
      console.error(err)
      appsignal.sendError(err)
    }
  }

  return receiptId
}

// The upload form of the modal on top, when one is open and takes receipts
function openModalZone() {
  return [...document.querySelectorAll('dialog[open]')]
    .flatMap(dialog => [
      ...dialog.querySelectorAll('[data-controller~="file-drop"]'),
    ])
    .findLast(zone =>
      zone.querySelector('[data-file-drop-target~="fileInput"]:not(:disabled)')
    )
}

export default class extends Controller {
  static targets = [
    'fileInput',
    'dropzone',
    'form',
    'uploadMethod',
    'sizeError',
  ]
  static values = {
    title: { type: String, default: 'Drop to add a receipt' },
    linking: { type: Boolean, default: false },
    globalPaste: { type: Boolean, default: false },
    receiptable: String,
    modal: String,
    maxBytes: Number,
  }

  initialize() {
    // Explanation: https://stackoverflow.com/a/21002544/10987085
    this.counter = 0

    this.submitting = false
  }

  connect() {
    this.pasteElement = this.globalPasteValue
      ? document.body
      : this.hasFormTarget
        ? this.formTarget
        : this.element

    this.paste = e => {
      // With a transaction open on top of the page, a paste anywhere is for
      // it, not for the page underneath (the Receipt Bin)
      const zone = this.globalPasteValue && openModalZone()
      if (zone && zone !== this.element) {
        // A paste inside its form is one it has already handled itself
        const controller =
          this.application.getControllerForElementAndIdentifier(
            zone,
            'file-drop'
          )
        if (!controller || controller.pasteElement.contains(e.target)) return
        e.dataTransfer = e.clipboardData
        return controller.drop(e)
      }

      e.dataTransfer = e.clipboardData
      this.drop(e)
    }
    this.pasteElement.addEventListener('paste', this.paste)
  }

  // <body> outlives the page, so its listener would keep pasting into a
  // Receipt Bin that's no longer there
  disconnect() {
    this.pasteElement.removeEventListener('paste', this.paste)
  }

  dragover(e) {
    e.preventDefault()
  }

  async drop(e) {
    if (!e.clipboardData) e.preventDefault()

    this.counter = 0
    this.hideDropzone()

    // Another zone's drop (a transaction's row on a page that takes drops
    // anywhere in the window) is that zone's to handle.
    if (!e.clipboardData && this.inAnotherZone(e)) return

    if (this.linkingValue) {
      const receiptId = extractId(e.dataTransfer)

      // "Ledger::Item:123": the type is namespaced, so split on the last colon
      const separator = this.receiptableValue.lastIndexOf(':')
      const receiptableType = this.receiptableValue.slice(0, separator)
      const receiptableId = this.receiptableValue.slice(separator + 1)
      const linkPath = this.modalValue

      if (receiptId && receiptableType && receiptableId) {
        return submitForm(linkPath, {
          receipt_id: receiptId,
          receiptable_type: receiptableType,
          receiptable_id: receiptableId,
          show_link: true,
          show_receipt_button: true,
        })
      }
    }

    // A row that already has its receipt has no upload form left
    if (!this.hasFileInputTarget) return

    if (this.fileInputTarget.disabled) return

    if (!e.dataTransfer.files.length) return

    this.fileInputTarget.files = e.dataTransfer.files
    this.fileInputTarget.dispatchEvent(new Event('change'))
    // checkSize (#15836) clears an oversized selection; don't submit the empty input
    if (!this.fileInputTarget.files.length) return

    if (
      this.hasUploadMethodTarget &&
      !this.submitting &&
      !this.uploadMethodTarget.value.endsWith('_drag_and_drop')
    ) {
      // Append `_drag_and_drop` to the upload method
      this.uploadMethodTarget.value += '_drag_and_drop'
    }

    if (this.hasFormTarget) {
      this.formTarget.requestSubmit()
    } else {
      this.element.requestSubmit()
    }

    this.submitting = true

    if (e.clipboardData && this.dropzoneTarget.contains(e.target))
      e.stopImmediatePropagation()

    if (
      this.hasUploadMethodTarget &&
      this.uploadMethodTarget.value.endsWith('_drag_and_drop')
    ) {
      this.uploadMethodTarget.value = this.uploadMethodTarget.value.slice(
        0,
        -'_drag_and_drop'.length
      )
    }

    this.submitting = false
  }

  checkType(e) {
    const accept = this.fileInputTarget.accept
    if (!accept) return

    const rules = accept
      .split(',')
      .map(rule => rule.trim().toLowerCase())
      .filter(Boolean)
    const allowed = file => {
      const name = file.name.toLowerCase()
      const type = (file.type || '').toLowerCase()
      return rules.some(rule => {
        if (rule.startsWith('.')) return name.endsWith(rule)
        if (rule.endsWith('/*')) return type.startsWith(rule.slice(0, -1))
        return type === rule
      })
    }

    const files = [...this.fileInputTarget.files]
    const rejected = files.filter(file => !allowed(file))
    if (!rejected.length) return

    if (this.hasSizeErrorTarget) {
      const names = rejected.map(file => file.name).join(', ')
      const several = files.length > 1 ? ', so nothing was uploaded' : ''
      this.sizeErrorTarget.textContent = `${names} ${rejected.length > 1 ? "aren't" : "isn't"} a supported file type${several}.`
      this.sizeErrorTarget.hidden = false
    }
    this.fileInputTarget.value = ''
    e.stopImmediatePropagation()
  }

  // Runs before form#submit so an oversized file is never direct-uploaded.
  checkSize(e) {
    if (!this.hasSizeErrorTarget) return
    const files = [...this.fileInputTarget.files]
    const tooBig = files.filter(file => file.size > this.maxBytesValue)
    this.sizeErrorTarget.hidden = !tooBig.length
    if (!tooBig.length) return

    const names = tooBig.map(file => file.name).join(', ')
    const limit = `${Math.round(this.maxBytesValue / 1024 / 1024)} MB`
    // The whole selection is dropped, so say so when other files were picked too
    const several = files.length > 1 ? ', so nothing was uploaded' : ''
    this.sizeErrorTarget.textContent = `${names} ${tooBig.length > 1 ? 'are' : 'is'} over ${limit}${several}. Upload a smaller file.`
    this.fileInputTarget.value = ''
    e.stopImmediatePropagation()
  }

  dragenter(e) {
    // Leave the highlight to the zone the file is over
    if (this.inAnotherZone(e)) {
      this.hideDropzone()
    } else {
      this.showDropzone()
    }
    this.counter++
  }

  dragleave() {
    this.counter--
    if (this.counter == 0) {
      this.hideDropzone()
    }
  }

  /* Utilities */

  inAnotherZone(e) {
    const zone = e.target.closest?.('[data-controller~="file-drop"]')
    return Boolean(zone) && zone !== this.element
  }

  showDropzone() {
    if (this.hasDropzoneTarget) {
      this.dropzoneTarget.classList.add('dropzone')
      return
    }

    if (!dropzone) {
      dropzone = document.createElement('div')
      dropzone.classList.add('file-dropzone')

      const title = document.createElement('h1')
      title.innerText = this.titleValue
      dropzone.appendChild(title)

      document.body.appendChild(dropzone)
      document.body.style.overflow = 'hidden'

      // Explanation: https://stackoverflow.com/a/24195487/10987085
      window.getComputedStyle(dropzone).opacity

      dropzone.classList.add('visible')
    }
  }

  hideDropzone() {
    if (this.hasDropzoneTarget) {
      this.dropzoneTarget.classList.remove('dropzone')
      return
    }

    if (dropzone) {
      dropzone.remove()
      dropzone = undefined
      document.body.style.overflow = 'auto'
    }
  }
}
