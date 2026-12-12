import { Controller } from '@hotwired/stimulus'

const MIN_OVERFLOW_PX = 0.5
const ZOOM_BUTTON_STEP = 0.25

export default class extends Controller {
  static targets = [
    'frame',
    'image',
    'content',
    'actions',
    'toolbar',
    'xField',
    'yField',
    'zoomField',
  ]
  static values = {
    x: Number,
    y: Number,
    zoom: Number,
    defaultX: { type: Number, default: 50 },
    defaultY: { type: Number, default: 50 },
    defaultZoom: { type: Number, default: 1 },
    maxZoom: { type: Number, default: 4 },
  }

  initialize() {
    this.editing = false
  }

  disconnect() {
    if (this.editing) this.cancel()
  }

  start() {
    if (this.editing) return

    this.editing = true
    this.original = { x: this.xValue, y: this.yValue, zoom: this.zoomValue }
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
    if (!this.editing) return

    this.xValue = this.original.x
    this.yValue = this.original.y
    this.zoomValue = this.original.zoom
    this.stop()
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
