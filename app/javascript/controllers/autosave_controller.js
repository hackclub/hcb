// Autosave is disabled for now: nothing uses this controller, so it is
// commented out rather than deleted. Uncomment it to bring autosave back.
//
// import { Controller } from '@hotwired/stimulus'
// import { Turbo } from '@hotwired/turbo-rails'
//
// import showConfirm from '../confirm'
//
// export default class extends Controller {
//   static targets = ['status', 'errors']
//   static values = {
//     wait: { type: Number, default: 1000 },
//     unsaved: Boolean,
//   }
//
//   connect() {
//     const initialSnapshot = this.snapshot(this.entries())
//     this.saved = this.unsavedValue ? null : initialSnapshot
//     this.retryDelay = 5000
//     this.failed = this.unsavedValue
//     this.failedSnapshot = this.unsavedValue ? initialSnapshot : null
//     this.disconnected = false
//     this.submitting = false
//     this.hasSaved = false
//     this.leaving = false
//     this.flushing = false
//     this.confirmingLeave = false
//     this.pendingVisitUrl = null
//     this.savePromise = null
//     this.inFlightSnapshot = null
//     this.idleStatus = this.hasStatusTarget ? this.statusTarget.textContent : ''
//
//     this.onBeforeUnload = this.beforeUnload.bind(this)
//     this.onBeforeVisit = this.beforeVisit.bind(this)
//     this.onVisibilityChange = this.visibilityChange.bind(this)
//     window.addEventListener('beforeunload', this.onBeforeUnload)
//     document.addEventListener('turbo:before-visit', this.onBeforeVisit)
//     document.addEventListener('visibilitychange', this.onVisibilityChange)
//   }
//
//   disconnect() {
//     this.disconnected = true
//     window.removeEventListener('beforeunload', this.onBeforeUnload)
//     document.removeEventListener('turbo:before-visit', this.onBeforeVisit)
//     document.removeEventListener('visibilitychange', this.onVisibilityChange)
//     clearTimeout(this.timer)
//
//     if (this.pending) this.save({ keepalive: true, force: true })
//   }
//
//   queue() {
//     if (this.submitting) return
//
//     clearTimeout(this.timer)
//     const currentSnapshot = this.snapshot(this.entries())
//     if (currentSnapshot === this.saved) {
//       this.failed = false
//       this.failedSnapshot = null
//       if (!this.request) this.showIdle()
//       return
//     }
//
//     if (this.failed && currentSnapshot !== this.failedSnapshot) {
//       this.failed = false
//       this.failedSnapshot = null
//     }
//
//     if (!this.failed) this.setStatus('Unsaved changes')
//     this.timer = setTimeout(() => this.save(), this.waitValue)
//   }
//
//   submitted(event) {
//     if (event.defaultPrevented) return
//
//     this.submitting = true
//     clearTimeout(this.timer)
//   }
//
//   submitEnded(event) {
//     if (!event.detail.success) this.submitting = false
//   }
//
//   save({ keepalive = false, force = false } = {}) {
//     clearTimeout(this.timer)
//
//     if (keepalive) {
//       return this.saveKeepalive({ force })
//     }
//
//     if (this.disconnected || this.submitting) return
//
//     if (this.savePromise) {
//       this.saveAgain = true
//       return this.savePromise
//     }
//
//     this.savePromise = this.runSaveLoop().finally(() => {
//       this.savePromise = null
//     })
//     return this.savePromise
//   }
//
//   async runSaveLoop() {
//     do {
//       this.saveAgain = false
//       if (this.disconnected || this.submitting) return
//
//       const entries = this.entries()
//       const snapshot = this.snapshot(entries)
//       if (snapshot === this.saved) {
//         if (!this.failed) this.showIdle()
//         return
//       }
//
//       this.hasSaved = true
//       this.setStatus('Saving…')
//       this.inFlightSnapshot = snapshot
//       const request = this.send(entries, { keepalive: false })
//       this.request = request
//
//       try {
//         const response = await request
//         this.retryDelay = 5000
//
//         if (response.status === 204) {
//           if (!this.disconnected) {
//             this.saved = snapshot
//             this.failed = false
//             this.failedSnapshot = null
//             this.clearErrors()
//           }
//         } else {
//           this.failed = true
//           this.failedSnapshot = snapshot
//           if (!this.disconnected) {
//             this.setStatus(await this.errorMessage(response), { error: true })
//           }
//           return
//         }
//       } catch {
//         this.failed = true
//         this.failedSnapshot = snapshot
//         if (this.disconnected || this.submitting) return
//
//         this.setStatus("Couldn't save. Check your connection; retrying soon.", {
//           error: true,
//         })
//         this.timer = setTimeout(() => this.save(), this.retryDelay)
//         this.retryDelay = Math.min(this.retryDelay * 2, 60000)
//         return
//       } finally {
//         this.request = null
//         this.inFlightSnapshot = null
//       }
//     } while (
//       !this.disconnected &&
//       !this.submitting &&
//       (this.saveAgain || this.dirty)
//     )
//
//     if (!this.disconnected && !this.submitting && !this.failed) {
//       this.showIdle()
//     }
//   }
//
//   saveKeepalive({ force = false } = {}) {
//     const entries = this.entries()
//     const snapshot = this.snapshot(entries)
//     if (snapshot === this.saved) return
//     if (!force && this.inFlightSnapshot === snapshot) return
//
//     const previous = this.saved
//     this.saved = snapshot
//     this.send(entries, { keepalive: true })
//       .then(response => {
//         if (response.status !== 204) throw response
//
//         this.failed = false
//         this.failedSnapshot = null
//         if (!this.disconnected) this.clearErrors()
//       })
//       .catch(async error => {
//         if (this.saved !== snapshot) return
//
//         this.saved = previous
//         this.failed = true
//         this.failedSnapshot = snapshot
//         if (!this.disconnected) {
//           this.setStatus(await this.errorMessage(error), { error: true })
//         }
//       })
//   }
//
//   send(entries, { keepalive }) {
//     const body = new FormData()
//     for (const [name, value] of entries) body.append(name, value)
//     body.append('autosave', 'true')
//
//     return fetch(this.element.action, {
//       method: 'PATCH',
//       body,
//       headers: { Accept: 'application/json' },
//       credentials: 'same-origin',
//       keepalive,
//     })
//   }
//
//   async flush() {
//     if (this.savePromise) {
//       if (
//         this.dirty &&
//         this.inFlightSnapshot !== this.snapshot(this.entries())
//       ) {
//         this.saveAgain = true
//       }
//       await this.savePromise
//     } else if (this.dirty) {
//       await this.save()
//     }
//   }
//
//   async errorMessage(response) {
//     if (response instanceof Response && response.status === 422) {
//       const body = await response.json().catch(() => null)
//       if (body?.errors?.length)
//         return `Couldn't save: ${body.errors.join(', ')}.`
//     }
//
//     return "Couldn't save. Copy anything you've typed, then reload the page."
//   }
//
//   beforeUnload(event) {
//     if (!this.pending) return
//
//     const failed = this.failed
//     this.save({ keepalive: true, force: true })
//     if (!failed) return
//
//     event.preventDefault()
//     event.returnValue = ''
//   }
//
//   beforeVisit(event) {
//     if (!this.pending) return
//
//     event.preventDefault()
//     const { url } = event.detail
//     this.pendingVisitUrl = url
//
//     if (this.failed) {
//       this.confirmLeave(url)
//       return
//     }
//
//     if (this.flushing) return
//
//     this.flushing = true
//     this.flush()
//       .then(() => {
//         const targetUrl = this.pendingVisitUrl
//         this.pendingVisitUrl = null
//         if (!targetUrl || this.leaving) return
//
//         if (this.failed || this.dirty) {
//           this.confirmLeave(targetUrl)
//         } else {
//           this.leaving = true
//           Turbo.visit(targetUrl)
//         }
//       })
//       .finally(() => {
//         this.flushing = false
//       })
//   }
//
//   confirmLeave(url) {
//     if (this.confirmingLeave) return
//
//     this.confirmingLeave = true
//     showConfirm("Some changes couldn't be saved and will be lost.", {
//       title: 'Leave without saving?',
//       confirmText: 'Leave',
//       dangerMode: true,
//     }).then(confirmed => {
//       this.confirmingLeave = false
//       if (!confirmed) return
//
//       this.leaving = true
//       Turbo.visit(url)
//     })
//   }
//
//   visibilityChange() {
//     if (document.visibilityState === 'hidden' && this.pending) {
//       this.save({ keepalive: true })
//     }
//   }
//
//   clearErrors() {
//     if (this.hasErrorsTarget) this.errorsTarget.hidden = true
//   }
//
//   showIdle() {
//     this.setStatus(this.hasSaved ? 'All changes saved' : this.idleStatus)
//   }
//
//   setStatus(text, { error = false } = {}) {
//     if (!this.hasStatusTarget) return
//
//     this.statusTarget.textContent = text
//     this.statusTarget.classList.toggle('error', error)
//     this.statusTarget.classList.toggle('muted', !error)
//   }
//
//   get pending() {
//     return !this.submitting && !this.leaving && this.dirty
//   }
//
//   get dirty() {
//     return this.snapshot(this.entries()) !== this.saved
//   }
//
//   // Drop file inputs so snapshots stay text-only and keepalive payloads stay small.
//   entries() {
//     return [...new FormData(this.element).entries()].filter(
//       ([, value]) => typeof value === 'string'
//     )
//   }
//
//   snapshot(entries) {
//     return new URLSearchParams(
//       entries.filter(([name]) => name !== 'authenticity_token')
//     ).toString()
//   }
// }
