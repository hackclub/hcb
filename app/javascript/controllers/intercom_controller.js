import { Controller } from '@hotwired/stimulus'

// The button stays a help center link if Intercom is slow or blocked.
export default class extends Controller {
  static values = { settings: Object }

  settingsValueChanged(settings) {
    window.intercomSettings = settings
  }

  connect() {
    if (window.Intercom) return

    const script = document.createElement('script')
    script.async = true
    script.src = `https://widget.intercom.io/widget/${this.settingsValue.app_id}`
    document.head.appendChild(script)
  }

  disconnect() {
    this.forget()
  }

  // Intercom restarts after every Turbo visit with whatever settings it finds,
  // even on pages without the button. It also restarts while Turbo reloads the
  // page after signing out, which would bring back the chat session that
  // signing out just ended.
  forget() {
    delete window.intercomSettings
  }
}
