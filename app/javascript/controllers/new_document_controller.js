import { Controller } from '@hotwired/stimulus'

import { humanSize } from '../common/human_size'

// The new document forms. Picking a file fills in the document's name, unless
// it was typed by hand. The admin form (documents/_admin_form) also has a drop
// zone, which shows the picked file and takes dropped ones.
export default class extends Controller {
  static targets = [
    'file',
    'name',
    'dropzone',
    'empty',
    'chosen',
    'fileName',
    'fileSize',
  ]

  connect() {
    this.nameTyped = this.hasNameTarget && this.nameTarget.value !== ''
  }

  fileChanged() {
    // Without the admin redesign's drop zone, keep filling in the raw file name.
    if (!this.hasDropzoneTarget) {
      this.nameTarget.value = this.fileTarget.files[0].name
      return
    }

    const file = this.fileTarget.files[0]
    this.showFile(file)
    if (!file || !this.hasNameTarget || this.nameTyped) return

    // "fiscal_sponsorship-letter.pdf" → "Fiscal sponsorship letter"
    const name = file.name
      .replace(/\.[^.]+$/, '')
      .replace(/[_-]+/g, ' ')
      .trim()
    this.nameTarget.value = name.charAt(0).toUpperCase() + name.slice(1)
  }

  nameEdited() {
    this.nameTyped = this.nameTarget.value !== ''
  }

  dragover(event) {
    event.preventDefault()
    this.dropzoneTarget.dataset.dragging = ''
  }

  dragleave(event) {
    if (this.dropzoneTarget.contains(event.relatedTarget)) return
    delete this.dropzoneTarget.dataset.dragging
  }

  drop(event) {
    event.preventDefault()
    delete this.dropzoneTarget.dataset.dragging

    const file = event.dataTransfer?.files[0]
    if (!file) return

    const transfer = new DataTransfer()
    transfer.items.add(file)
    this.fileTarget.files = transfer.files
    this.fileChanged()
  }

  // The drop zone's "Remove" button clears the picked file.
  remove(event) {
    event.preventDefault()
    this.fileTarget.value = ''
    this.showFile(undefined)
  }

  showFile(file) {
    if (!this.hasChosenTarget) return

    this.emptyTarget.classList.toggle('hidden', !!file)
    this.chosenTarget.classList.toggle('hidden', !file)
    this.chosenTarget.classList.toggle('flex', !!file)
    if (!file) return

    this.fileNameTarget.textContent = file.name
    this.fileSizeTarget.textContent = humanSize(file.size)
  }
}
