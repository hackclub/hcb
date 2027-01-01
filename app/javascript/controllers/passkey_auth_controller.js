import { Controller } from '@hotwired/stimulus'
import { get } from '@github/webauthn-json'
import submitForm from '../common/submitForm'
import fingerprint from '../common/fingerprint'
import { appsignal } from '../appsignal'

const LOGIN_FIELDS = ['return_to', 'purpose', 'referral_link_id']

// Challenges last 15 minutes (Login::EXPIRATION). Autofill waits on one for as
// long as the page is open, so it swaps in a fresh one before then.
const CHALLENGE_REFRESH_MS = 10 * 60 * 1000

const MESSAGES = {
  cancelled: 'No passkey was used. Try again, or continue with email.',
  throttled: 'Too many passkey attempts. Please try again later.',
  offline: "We couldn't reach HCB. Check your connection and try again.",
  unavailable:
    'Passkey sign-in is unavailable right now. Continue with email instead.',
  failed:
    "We couldn't sign you in with that passkey. Try again or continue with email.",
}

// Rack::Attack answers a throttled request with 429 and a banned one with 403
const kindForStatus = status =>
  [403, 429].includes(status)
    ? 'throttled'
    : status >= 500
      ? 'unavailable'
      : 'failed'

const failure = kind => Object.assign(new Error(kind), { kind })

export default class extends Controller {
  static targets = ['option', 'error']

  connect() {
    this.activeMediation = null
    this.cancelledForEmail = false
    this.refreshAutofillAt = Infinity

    // Going back restores the page as it was left, which may be mid-prompt
    this.setBusy(false)
    this.errorTarget.classList.add('display-none')

    if (!window.PublicKeyCredential) {
      this.optionTargets.forEach(option => option.remove())
      return
    }

    if (document.documentElement.hasAttribute('data-turbo-preview')) return

    document.addEventListener('visibilitychange', this.refreshAutofill)
    this.startAutofill()
  }

  disconnect() {
    document.removeEventListener('visibilitychange', this.refreshAutofill)
    this.abort()
  }

  signIn(event) {
    event.preventDefault()
    if (this.activeMediation == 'optional') return

    this.trigger = event.currentTarget
    this.cancelledForEmail = false
    this.authenticate('optional')
  }

  cancel() {
    this.cancelledForEmail = true
    if (this.activeMediation == 'conditional') this.abort()
  }

  abort() {
    clearTimeout(this.refreshTimer)
    this.abortController?.abort()
    this.abortController = null
    this.activeMediation = null
  }

  async startAutofill() {
    if (this.activeMediation || this.cancelledForEmail) return

    const available =
      await PublicKeyCredential.isConditionalMediationAvailable?.()
    if (
      !available ||
      !this.element.isConnected ||
      this.activeMediation ||
      this.cancelledForEmail
    )
      return

    this.authenticate('conditional')
  }

  // Runs when autofill's challenge is close to expiring, and whenever the tab
  // is looked at again: the timer stops while a laptop sleeps, and a tab left
  // in the background shouldn't ask for a new challenge every ten minutes.
  refreshAutofill = () => {
    if (document.hidden || Date.now() < this.refreshAutofillAt) return

    if (this.activeMediation == 'conditional') this.authenticate('conditional')
    // The last request failed (offline, say), so there's nothing to replace
    else this.startAutofill()
  }

  async authenticate(mediation) {
    this.abort()
    const abortController = new AbortController()
    this.abortController = abortController
    this.activeMediation = mediation

    // Autofill restarts in the background after a failed attempt, and must
    // leave that attempt's message on screen.
    if (mediation != 'conditional') {
      this.errorTarget.classList.add('display-none')
      this.setBusy(true)
    }

    try {
      const { timeout, ...publicKey } = await this.options(
        abortController.signal
      )
      if (abortController.signal.aborted) return

      if (mediation == 'conditional') {
        this.refreshAutofillAt = Date.now() + CHALLENGE_REFRESH_MS
        this.refreshTimer = setTimeout(
          this.refreshAutofill,
          CHALLENGE_REFRESH_MS
        )
      }

      const credential = await get({
        publicKey:
          mediation == 'conditional' ? publicKey : { timeout, ...publicKey },
        mediation,
        signal: abortController.signal,
      })
      if (abortController.signal.aborted) return

      // They've used their passkey, so autofill's refresh must not abort this
      clearTimeout(this.refreshTimer)
      this.refreshAutofillAt = Infinity
      this.activeMediation = mediation = 'submitting'

      this.setBusy(true)
      const fingerprintData = await fingerprint()
      if (abortController.signal.aborted) return

      this.submit({
        credential: JSON.stringify(credential),
        ...this.loginParams(),
        ...fingerprintData,
      })
    } catch (e) {
      if (this.abortController === abortController) {
        this.activeMediation = null
      }

      if (abortController.signal.aborted) return

      this.setBusy(false)
      if (mediation == 'conditional') {
        // Try again when the tab is next looked at
        this.refreshAutofillAt = 0
        return
      }

      // NotAllowedError covers a dismissed prompt, a timeout and a device
      // with no passkey for HCB; browsers don't say which.
      this.fail(
        e.kind || (e.name == 'NotAllowedError' ? 'cancelled' : 'failed')
      )
      if (!e.kind && e.name != 'NotAllowedError') {
        console.error(e)
        appsignal.sendError(e)
      }

      this.startAutofill()
    }
  }

  async options(signal) {
    const response = await fetch('/logins/passkey_options', { signal }).catch(
      e => {
        throw e.name == 'AbortError' ? e : failure('offline')
      }
    )
    if (!response.ok) throw failure(kindForStatus(response.status))

    return response.json()
  }

  submit(params) {
    const form = submitForm('/logins/passkey', params)

    form.addEventListener('turbo:submit-end', ({ detail }) => {
      // Turbo renders an HTML response itself, error pages included. A rate
      // limit's plain text or a dropped connection renders nothing, which
      // would leave this page with every button disabled.
      if (detail.success || detail.fetchResponse?.isHTML) return

      form.remove()
      this.activeMediation = null
      this.fail(
        detail.fetchResponse
          ? kindForStatus(detail.fetchResponse.statusCode)
          : 'offline'
      )
      this.startAutofill()
    })
  }

  fail(kind) {
    this.setBusy(false)
    this.errorTarget.textContent = MESSAGES[kind]
    this.errorTarget.classList.remove('display-none')
    // Disabling the button for the prompt dropped its focus
    this.trigger?.focus()
  }

  loginParams() {
    const data = new FormData(this.element)

    return Object.fromEntries(
      LOGIN_FIELDS.map(field => `login[${field}]`)
        .filter(name => data.get(name))
        .map(name => [name, data.get(name)])
    )
  }

  setBusy(busy) {
    this.element.querySelectorAll('input[type=submit], button').forEach(x => {
      x.disabled = busy
      // The button that was pressed shows a spinner
      x.toggleAttribute('data-loading', busy && x === this.trigger)
    })
  }
}
