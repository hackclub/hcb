import { Controller } from '@hotwired/stimulus'
import { Turbo } from '@hotwired/turbo-rails'

import showConfirm from '../confirm'

export default class extends Controller {
  static targets = ['status']
  static values = {
    wait: { type: Number, default: 1000 },
    unsaved: Boolean,
  }

  connect() {
    this.saved = this.unsavedValue ? null : this.snapshot(this.formData())
    this.failed = this.unsavedValue
    this.submitting = false
    this.hasSaved = false
    this.idleStatus = this.hasStatusTarget ? this.statusTarget.textContent : ''

    this.onBeforeUnload = this.beforeUnload.bind(this)
    this.onBeforeVisit = this.beforeVisit.bind(this)
    this.onVisibilityChange = this.visibilityChange.bind(this)
    window.addEventListener('beforeunload', this.onBeforeUnload)
    document.addEventListener('turbo:before-visit', this.onBeforeVisit)
    document.addEventListener('visibilitychange', this.onVisibilityChange)
  }

  disconnect() {
    window.removeEventListener('beforeunload', this.onBeforeUnload)
    document.removeEventListener('turbo:before-visit', this.onBeforeVisit)
    document.removeEventListener('visibilitychange', this.onVisibilityChange)
    clearTimeout(this.timer)

    if (this.pending) this.save({ keepalive: true })
  }

  queue() {
    if (this.submitting) return

    clearTimeout(this.timer)
    if (!this.dirty) {
      this.failed = false
      if (!this.request) this.showIdle()
      return
    }

    this.setStatus('Unsaved changes')
    this.timer = setTimeout(() => this.save(), this.waitValue)
  }

  submitted(event) {
    if (event.defaultPrevented) return

    this.submitting = true
    clearTimeout(this.timer)
  }

  submitEnded(event) {
    if (!event.detail.success) this.submitting = false
  }

  async save({ keepalive = false } = {}) {
    clearTimeout(this.timer)

    if (this.request && !keepalive) {
      this.saveAgain = true
      return
    }

    const data = this.formData()
    const snapshot = this.snapshot(data)
    if (snapshot === this.saved) return

    data.append('autosave', 'true')

    const request = fetch(this.element.action, {
      method: 'PATCH',
      body: data,
      headers: { Accept: 'application/json' },
      credentials: 'same-origin',
      keepalive,
    })
    if (keepalive) return

    this.hasSaved = true
    this.setStatus('Saving…')
    this.request = request
    try {
      const response = await request

      if (response.status === 204) {
        this.saved = snapshot
        this.failed = false
      } else {
        this.failed = true
        this.setStatus(await this.errorMessage(response), { error: true })
      }
    } catch {
      this.failed = true
      this.setStatus("Couldn't save. Check your connection; retrying soon.", {
        error: true,
      })
      this.timer = setTimeout(() => this.save(), 5000)
    } finally {
      this.request = null
    }

    if (this.submitting) return

    if (this.saveAgain || (this.dirty && !this.failed)) {
      this.saveAgain = false
      this.save()
    } else if (!this.failed) {
      this.showIdle()
    }
  }

  async errorMessage(response) {
    if (response.status === 422) {
      const body = await response.json().catch(() => null)
      if (body?.errors?.length)
        return `Couldn't save: ${body.errors.join(', ')}.`
    }

    return "Couldn't save. Copy anything you've typed, then reload the page."
  }

  beforeUnload(event) {
    if (!this.pending) return

    this.save({ keepalive: true })

    event.preventDefault()
    event.returnValue = ''
  }

  beforeVisit(event) {
    if (!this.pending || !this.failed) return

    event.preventDefault()
    const { url } = event.detail
    showConfirm("Some changes couldn't be saved and will be lost.", {
      title: 'Leave without saving?',
      confirmText: 'Leave',
      dangerMode: true,
    }).then(confirmed => {
      if (!confirmed) return

      this.leaving = true
      Turbo.visit(url)
    })
  }

  visibilityChange() {
    if (document.visibilityState === 'hidden' && this.pending) {
      this.save({ keepalive: true })
    }
  }

  showIdle() {
    this.setStatus(this.hasSaved ? 'All changes saved' : this.idleStatus)
  }

  setStatus(text, { error = false } = {}) {
    if (!this.hasStatusTarget) return

    this.statusTarget.textContent = text
    this.statusTarget.classList.toggle('error', error)
    this.statusTarget.classList.toggle('muted', !error)
  }

  get pending() {
    return !this.submitting && !this.leaving && this.dirty
  }

  get dirty() {
    return this.snapshot(this.formData()) !== this.saved
  }

  formData() {
    return new FormData(this.element)
  }

  snapshot(data) {
    const entries = [...data.entries()].filter(
      ([name, value]) =>
        name !== 'authenticity_token' && typeof value === 'string'
    )
    return new URLSearchParams(entries).toString()
  }
}
