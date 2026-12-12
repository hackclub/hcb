import { Controller } from '@hotwired/stimulus'
import { Turbo } from '@hotwired/turbo-rails'

import { addLayer, removeLayer } from '../layers'

const MIN_OVERFLOW_PX = 0.5
const ZOOM_BUTTON_STEP = 0.25

export default class extends Controller {
  static targets = [
    'frame',
    'image',
    'overlay',
    'content',
    'heading',
    'lead',
    'actions',
    'fileInput',
    'toolbar',
    'xField',
    'yField',
    'zoomField',
    'submitButton',
    'error',
  ]
  static values = {
    x: Number,
    y: Number,
    zoom: Number,
    defaultX: { type: Number, default: 50 },
    defaultY: { type: Number, default: 50 },
    defaultZoom: { type: Number, default: 1 },
    maxZoom: { type: Number, default: 4 },
    hasImage: Boolean,
  }

  initialize() {
    this.editing = false
    this.saving = false
    this.pendingFile = null
    this.previewUrl = null
  }

  disconnect() {
    if (this.editing) this.cancel()
    removeLayer(this)
    this.revokePreviewUrl()
  }

  chooseFile(event) {
    const file = event.target.files?.[0]
    if (!file) return

    if (!this.editing) {
      this.original = {
        x: this.xValue,
        y: this.yValue,
        zoom: this.zoomValue,
        src: this.imageTarget.getAttribute('src'),
        hadImage: this.hasImageValue,
      }
    }

    this.revokePreviewUrl()
    this.pendingFile = file
    this.previewUrl = URL.createObjectURL(file)
    this.imageTarget.src = this.previewUrl
    this.showImageChrome(true)
    this.xValue = this.defaultXValue
    this.yValue = this.defaultYValue
    this.zoomValue = this.defaultZoomValue

    this.clearError()
    this.enterEditMode()
  }

  start() {
    if (this.editing || !this.hasImageValue) return

    this.original = {
      x: this.xValue,
      y: this.yValue,
      zoom: this.zoomValue,
      src: this.imageTarget.getAttribute('src'),
      hadImage: this.hasImageValue,
    }
    this.clearError()
    this.enterEditMode()
  }

  enterEditMode() {
    this.editing = true
    addLayer(this, () => this.cancel())
    this.render()

    this.actionsTarget.hidden = true
    this.toolbarTarget.hidden = false
    this.contentTarget.inert = true
    this.contentTarget.classList.add('pointer-events-none', 'opacity-50')

    const frame = this.frameTarget
    frame.classList.add(
      'cursor-grab',
      'touch-none',
      'select-none',
      'ring-2',
      'ring-inset',
      'ring-white/70'
    )
    frame.setAttribute('tabindex', '0')
    frame.setAttribute('role', 'application')
    frame.setAttribute(
      'aria-label',
      'Header image position. Drag, or use the arrow keys, to move the image.'
    )
    frame.focus({ preventScroll: true })
  }

  stop() {
    this.editing = false
    this.dragging = null
    removeLayer(this)
    this.clearError()

    this.actionsTarget.hidden = false
    this.toolbarTarget.hidden = true
    this.contentTarget.inert = false
    this.contentTarget.classList.remove('pointer-events-none', 'opacity-50')

    const frame = this.frameTarget
    frame.classList.remove(
      'cursor-grab',
      'cursor-grabbing',
      'touch-none',
      'select-none',
      'ring-2',
      'ring-inset',
      'ring-white/70'
    )
    frame.removeAttribute('tabindex')
    frame.removeAttribute('role')
    frame.removeAttribute('aria-label')
  }

  cancel() {
    if (!this.editing || this.saving) return

    this.xValue = this.original.x
    this.yValue = this.original.y
    this.zoomValue = this.original.zoom

    if (this.pendingFile) {
      this.pendingFile = null
      if (this.hasFileInputTarget) this.fileInputTarget.value = ''
      this.revokePreviewUrl()
      if (this.original.hadImage && this.original.src) {
        this.imageTarget.src = this.original.src
      } else {
        this.imageTarget.removeAttribute('src')
        this.showImageChrome(false)
      }
    }

    this.stop()
  }

  async save(event) {
    event.preventDefault()
    if (this.saving) return

    this.saving = true
    this.clearError()
    this.setSavingState(true)

    const body = new FormData(this.toolbarTarget)
    if (this.pendingFile) {
      body.append('event[donation_header_image]', this.pendingFile)
    }
    body.append('autosave', 'true')

    try {
      const response = await fetch(this.toolbarTarget.action, {
        method: 'PATCH',
        body,
        headers: { Accept: 'application/json' },
        credentials: 'same-origin',
      })

      if (response.status === 204) {
        if (this.pendingFile) {
          this.pendingFile = null
          if (this.hasFileInputTarget) this.fileInputTarget.value = ''
          this.editing = false
          removeLayer(this)
          Turbo.visit(window.location.href, { action: 'replace' })
        } else {
          this.stop()
        }
        return
      }

      this.showError(await this.errorMessage(response))
    } catch {
      this.showError("Couldn't save. Check your connection and try again.")
    } finally {
      this.saving = false
      this.setSavingState(false)
    }
  }

  showImageChrome(visible) {
    if (this.hasImageTarget) this.imageTarget.hidden = !visible
    if (this.hasOverlayTarget) this.overlayTarget.hidden = !visible
    if (this.hasHeadingTarget) {
      this.headingTarget.classList.toggle('smoke', visible)
      this.headingTarget.classList.toggle('drop-shadow-lg', visible)
    }
    if (this.hasLeadTarget) {
      this.leadTarget.classList.toggle('muted', visible)
      this.leadTarget.classList.toggle('secondary', !visible)
    }
  }

  revokePreviewUrl() {
    if (!this.previewUrl) return

    URL.revokeObjectURL(this.previewUrl)
    this.previewUrl = null
  }

  setSavingState(saving) {
    if (!this.hasSubmitButtonTarget) return

    this.submitButtonTarget.disabled = saving
    this.submitButtonTarget.value = saving ? 'Saving…' : 'Save'
  }

  showError(message) {
    if (!this.hasErrorTarget) return

    this.errorTarget.textContent = message
    this.errorTarget.hidden = false
  }

  clearError() {
    if (!this.hasErrorTarget) return

    this.errorTarget.textContent = ''
    this.errorTarget.hidden = true
  }

  async errorMessage(response) {
    if (response.status === 422) {
      const body = await response.json().catch(() => null)
      if (body?.errors?.length)
        return `Couldn't save: ${body.errors.join(', ')}.`
    }

    return "Couldn't save. Please try again."
  }

  reset() {
    this.xValue = this.defaultXValue
    this.yValue = this.defaultYValue
    this.zoomValue = this.defaultZoomValue
  }

  zoom(event) {
    this.zoomValue = parseFloat(event.target.value)
  }

  zoomIn() {
    this.zoomValue = clampZoom(
      this.zoomValue + ZOOM_BUTTON_STEP,
      this.defaultZoomValue,
      this.maxZoomValue
    )
  }

  zoomOut() {
    this.zoomValue = clampZoom(
      this.zoomValue - ZOOM_BUTTON_STEP,
      this.defaultZoomValue,
      this.maxZoomValue
    )
  }

  grab(event) {
    if (!this.editing || event.button !== 0) return

    event.preventDefault()
    this.frameTarget.setPointerCapture(event.pointerId)
    this.frameTarget.classList.add('cursor-grabbing')
    this.dragging = {
      pointerId: event.pointerId,
      clientX: event.clientX,
      clientY: event.clientY,
      x: this.xValue,
      y: this.yValue,
    }
  }

  drag(event) {
    const start = this.dragging
    if (!start || event.pointerId !== start.pointerId) return

    const overflow = this.overflow()
    if (overflow.x > MIN_OVERFLOW_PX) {
      this.xValue = clamp(
        start.x - ((event.clientX - start.clientX) / overflow.x) * 100
      )
    }
    if (overflow.y > MIN_OVERFLOW_PX) {
      this.yValue = clamp(
        start.y - ((event.clientY - start.clientY) / overflow.y) * 100
      )
    }
  }

  release(event) {
    if (!this.dragging || event.pointerId !== this.dragging.pointerId) return

    this.dragging = null
    this.frameTarget.classList.remove('cursor-grabbing')
  }

  nudge(event) {
    if (!this.editing) return

    const step = event.shiftKey ? 10 : 1
    const moves = {
      ArrowLeft: ['xValue', 'x', step],
      ArrowRight: ['xValue', 'x', -step],
      ArrowUp: ['yValue', 'y', step],
      ArrowDown: ['yValue', 'y', -step],
    }
    const move = moves[event.key]
    if (move) {
      event.preventDefault()
      const [valueKey, axis, by] = move
      if (this.overflow()[axis] > MIN_OVERFLOW_PX) {
        this[valueKey] = clamp(this[valueKey] + by)
      }
    } else if (event.key === 'Enter') {
      event.preventDefault()
      this.toolbarTarget.requestSubmit()
    }
  }

  overflow() {
    const { clientWidth: width, clientHeight: height } = this.frameTarget
    const { naturalWidth, naturalHeight } = this.imageTarget
    if (!naturalWidth || !naturalHeight) return { x: 0, y: 0 }

    const cover = Math.max(width / naturalWidth, height / naturalHeight)
    const scale = cover * this.zoomValue
    return {
      x: naturalWidth * scale - width,
      y: naturalHeight * scale - height,
    }
  }

  xValueChanged() {
    this.render()
  }

  yValueChanged() {
    this.render()
  }

  zoomValueChanged() {
    this.render()
  }

  render() {
    if (!this.hasImageTarget) return

    const x = round(this.xValue)
    const y = round(this.yValue)
    const zoom = Math.round(this.zoomValue * 1000) / 1000
    const focalPoint = `${x}% ${y}%`

    Object.assign(this.imageTarget.style, {
      objectPosition: focalPoint,
      transformOrigin: focalPoint,
      transform: `scale(${zoom})`,
    })

    if (this.hasXFieldTarget) this.xFieldTarget.value = x
    if (this.hasYFieldTarget) this.yFieldTarget.value = y
    if (this.hasZoomFieldTarget) this.zoomFieldTarget.value = zoom
  }
}

function clamp(percent) {
  return Math.min(100, Math.max(0, percent))
}

function clampZoom(zoom, min, max) {
  return Math.min(max, Math.max(min, zoom))
}

function round(percent) {
  return Math.round(percent * 100) / 100
}
