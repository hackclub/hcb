import { Controller } from '@hotwired/stimulus'
import { Turbo } from '@hotwired/turbo-rails'

const STEPS = ['started', 'authorized', 'connected', 'tool_called']
const POLL_INTERVAL = 2000

// The "Connect an AI assistant" modal on Settings → Integrations
// (integrations/_mcp_integration). While it's open, polls
// UsersController#mcp_onboarding_status and moves the stepper along as the
// assistant reaches HCB, gets approved, connects and calls its first tool.
export default class extends Controller {
  static targets = ['progress', 'step', 'agent']
  static values = { url: String, since: Number }

  // Opening the modal moves it to <body> (app/javascript/modal.js), which
  // disconnects and reconnects this controller right after `modal:open`
  connect() {
    if (this.element.open) this.start()
  }

  disconnect() {
    this.pause()
  }

  start() {
    if (this.timer || this.finished) return

    this.poll()
    this.timer = setInterval(() => this.poll(), POLL_INTERVAL)
    this.onVisibilityChange = () => {
      if (document.visibilityState === 'visible') this.poll()
    }
    document.addEventListener('visibilitychange', this.onVisibilityChange)
  }

  pause() {
    clearInterval(this.timer)
    this.timer = null
    if (this.onVisibilityChange) {
      document.removeEventListener('visibilitychange', this.onVisibilityChange)
      this.onVisibilityChange = null
    }
  }

  stop() {
    this.pause()

    // Show the newly connected assistant in the list behind the modal
    if (this.authorized && this.element.isConnected) {
      this.authorized = false
      Turbo.visit(window.location.href, { action: 'replace' })
    }
  }

  async poll() {
    if (document.visibilityState === 'hidden' || this.polling) return
    this.polling = true

    try {
      const url = new URL(this.urlValue, window.location.origin)
      url.searchParams.set('since', this.sinceValue)
      const response = await fetch(url, {
        headers: { Accept: 'application/json' },
        credentials: 'same-origin',
      })
      if (response.ok) this.render(await response.json())
    } catch {
      // Try again on the next tick
    } finally {
      this.polling = false
    }
  }

  render(status) {
    // The first step not done yet is the one in progress
    const current = STEPS.findIndex(step => !status[step])

    this.stepTargets.forEach(element => {
      const index = STEPS.indexOf(element.dataset.step)
      element.dataset.state =
        current === -1 || index < current
          ? 'done'
          : index === current
            ? 'active'
            : 'pending'
    })

    // Picks which message shows under the stepper
    this.progressTarget.dataset.current =
      current === -1 ? 'done' : STEPS[current]

    // Name the assistant in the messages once we know who's connecting
    if (status.agent) {
      this.agentTargets.forEach(element => {
        element.textContent = status.agent.name
      })
    }

    this.authorized ||= status.authorized
    if (current === -1) {
      this.finished = true
      this.pause()
    }
  }
}
