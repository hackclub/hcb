import { Controller } from '@hotwired/stimulus'

// A <turbo-frame src> whose content loads on demand (a ledger row's tag menu,
// see ledger/items/_lazy_tag_menu_content). Shows `message` in place of the
// loading state if the content doesn't come: a network error, or a response
// without the frame (a 403 for someone who lost access, an error page).
//
// Dispatches `lazy-frame:settled` (bubbling) once it has loaded or failed, so
// a container sized around it, like a menu, can place itself again.
export default class extends Controller {
  static targets = ['loading', 'error']
  static values = { message: String }

  loaded() {
    this.dispatch('settled')
  }

  failed(event) {
    // Turbo would otherwise replace the frame's content with "Content missing"
    event.preventDefault()
    if (this.hasLoadingTarget) this.loadingTarget.remove()
    if (this.hasErrorTarget) this.errorTarget.textContent = this.messageValue
    this.dispatch('settled')
  }
}
