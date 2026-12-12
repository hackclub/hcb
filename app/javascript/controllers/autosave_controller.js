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
    this.saved = this.unsavedValue ? null : this.snapshot(this.entries())
    this.retryDelay = 5000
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

    if (!this.failed) this.setStatus('Unsaved changes')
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

    const entries = this.entries()
    const snapshot = this.snapshot(entries)
    if (snapshot === this.saved) return

    const body = new FormData()
    for (const [name, value] of entries) body.append(name, value)
    body.append('autosave', 'true')

    const request = fetch(this.element.action, {
      method: 'PATCH',
      body,
      headers: { Accept: 'application/json' },
      credentials: 'same-origin',
      keepalive,
    })

    if (keepalive) {
      const previous = this.saved
      this.saved = snapshot
      request
        .then(response => {
          if (response.status !== 204) throw response
        })
        .catch(async error => {
          if (this.saved !== snapshot) return

          this.saved = previous
          this.failed = true
          this.setStatus(await this.errorMessage(error), { error: true })
        })
      return
    }

    this.hasSaved = true
    this.setStatus('Saving…')
    this.request = request
    try {
      const response = await request
      this.retryDelay = 5000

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
      this.timer = setTimeout(() => this.save(), this.retryDelay)
      this.retryDelay = Math.min(this.retryDelay * 2, 60000)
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
    if (response instanceof Response && response.status === 422) {
      const body = await response.json().catch(() => null)
      if (body?.errors?.length)
        return `Couldn't save: ${body.errors.join(', ')}.`
    }

    return "Couldn't save. Copy anything you've typed, then reload the page."
  }

  beforeUnload(event) {
    if (!this.pending) return

    const failed = this.failed
    this.save({ keepalive: true })
    if (!failed) return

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
    return this.snapshot(this.entries()) !== this.saved
  }

  entries() {
    return [...new FormData(this.element).entries()].filter(
      ([, value]) => typeof value === 'string'
    )
  }

  snapshot(entries) {
    return new URLSearchParams(
      entries.filter(([name]) => name !== 'authenticity_token')
    ).toString()
  }
}
