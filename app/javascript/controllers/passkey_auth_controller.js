import { Controller } from '@hotwired/stimulus'
import { get } from '@github/webauthn-json'
import submitForm from '../common/submitForm'
import fingerprint from '../common/fingerprint'
import { appsignal } from '../appsignal'

const LOGIN_FIELDS = ['return_to', 'purpose', 'referral_link_id']

export default class extends Controller {
  static targets = ['option', 'error']

  connect() {
    this.activeMediation = null
    this.cancelledForEmail = false

    if (!window.PublicKeyCredential) {
      this.optionTargets.forEach(option => option.remove())
      return
    }

    if (document.documentElement.hasAttribute('data-turbo-preview')) return

    this.startAutofill()
  }

  disconnect() {
    this.abortController?.abort()
    this.abortController = null
    this.activeMediation = null
  }

  signIn(event) {
    event.preventDefault()
    if (this.activeMediation == 'optional') return

    this.cancelledForEmail = false
    this.authenticate('optional')
  }

  cancel() {
    this.cancelledForEmail = true
    if (this.activeMediation == 'conditional') {
      this.abortController?.abort()
      this.abortController = null
      this.activeMediation = null
    }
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

  async authenticate(mediation) {
    this.abortController?.abort()
    const abortController = new AbortController()
    this.abortController = abortController
    this.activeMediation = mediation

    this.errorTarget.classList.add('display-none')
    if (mediation != 'conditional') this.setBusy(true)

    try {
      const { timeout, ...publicKey } = await this.options(
        abortController.signal
      )
      if (abortController.signal.aborted) return

      const credential = await get({
        publicKey:
          mediation == 'conditional' ? publicKey : { timeout, ...publicKey },
        mediation,
        signal: abortController.signal,
      })
      if (abortController.signal.aborted) return

      this.setBusy(true)
      const fingerprintData = await fingerprint()
      if (abortController.signal.aborted) return

      submitForm('/logins/passkey', {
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
      if (mediation == 'conditional') return

      if (e.name != 'NotAllowedError') {
        this.errorTarget.classList.remove('display-none')
        console.error(e)
        appsignal.sendError(e)
      }

      this.startAutofill()
    }
  }

  async options(signal) {
    const response = await fetch('/logins/passkey_options', { signal })
    if (!response.ok)
      throw new Error(`Failed to load passkey options (${response.status})`)

    return response.json()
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
    this.element
      .querySelectorAll('input[type=submit], button')
      .forEach(x => (x.disabled = busy))
  }
}
