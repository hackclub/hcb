import { Controller } from '@hotwired/stimulus'

// A <turbo-frame src> whose content loads on demand (a ledger row's tag menu,
// see ledger/items/_lazy_tag_menu_content). Shows `message` in place of the
// loading state if the content doesn't come: a network error, an error status
// (a 403 for someone who lost access, a 500, an empty 502 from a proxy), or a
// page without the frame.
//
// Dispatches `lazy-frame:settled` (bubbling) once it has loaded or failed, so
// a container sized around it, like a menu, can place itself again.
export default class extends Controller {
  static targets = ['loading', 'error']
  static values = { message: String }

  loaded() {
    this.dispatch('settled')
  }

  // turbo:before-fetch-response: Turbo renders nothing at all for an error
  // status with an empty body, so that can't wait for frame-missing
  checkResponse(event) {
    if (!event.detail.fetchResponse.succeeded) this.showError()
  }

  // turbo:frame-missing and turbo:fetch-request-error
  failed(event) {
    // Turbo would otherwise replace the frame's content with "Content missing"
    if (event.type == 'turbo:frame-missing') event.preventDefault()
    this.showError()
  }

  showError() {
    if (this.failedAlready) return
    this.failedAlready = true
    if (this.hasLoadingTarget) this.loadingTarget.remove()
    if (this.hasErrorTarget) this.errorTarget.textContent = this.messageValue
    this.dispatch('settled')
  }
}
