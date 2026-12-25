import { Controller } from '@hotwired/stimulus'
import { get } from '@github/webauthn-json'
import submitForm from '../common/submitForm'
import fingerprint from '../common/fingerprint'
import { appsignal } from '../appsignal'

export default class extends Controller {
  static targets = [
    'authForm',
    'loginEmailInput',
    'error',
    'loginCode',
    'continueButton',
    'loginPreferenceWebauthnInput',
  ]

  static values = {
    requireWebauthnPreference: Boolean,
    loginId: String,
  }

  initialize() {
    this.submitting = false
  }

  connect() {
    if (
      this.hasLoginPreferenceWebauthnInputTarget &&
      this.loginPreferenceWebauthnInputTarget.checked &&
      location.pathname.includes('/security_key')
    ) {
      this.submit()
    }
  }

  loginEmailInputTargetConnected() {
    this.loginEmailInputTarget.value ||= localStorage.getItem('login_email')
  }

  async submit(event) {
    if (this.submitting) return

    if (
      this.hasLoginPreferenceWebauthnInputTarget &&
      !this.loginPreferenceWebauthnInputTarget.checked
    ) {
      return
    }

    event?.preventDefault?.()
    event?.stopImmediatePropagation?.()

    this.disableForm()

    const loginEmail = this.loginEmailInputTarget.value

    try {
      const options = await this.fetchWebAuthnOptions(loginEmail)

      if (this.hasLoginCodeTarget) {
        this.loginCodeTarget.classList.remove('display-none')
      }

      const credential = await get({
        publicKey: options,
      })

      this.storeLoginEmail(loginEmail)

      submitForm(
        this.loginIdValue
          ? `/logins/${this.loginIdValue}/complete`
          : `/logins/complete`,
        {
          credential: JSON.stringify(credential),
          method: 'webauthn',
          ...(await fingerprint()),
        }
      )
    } catch (e) {
      if (e.message == "User doesn't have WebAuthn enabled") {
        // Submit the form normally
        this.storeLoginEmail(loginEmail)

        this.submitting = true
        event?.target?.requestSubmit?.()
      } else {
        // Show an error
        this.enableForm()

        this.errorTarget.classList.remove('display-none')

        console.error(e)
        appsignal.sendError(e)
      }
    }
  }

  disableForm() {
    this.authFormTarget
      .querySelectorAll('input[type=submit], button')
      .forEach(x => (x.disabled = true))
    this.continueButtonTarget.toggleAttribute('data-loading', true)
  }

  enableForm() {
    this.authFormTarget
      .querySelectorAll('input[type=submit], button')
      .forEach(x => (x.disabled = false))
    this.continueButtonTarget.toggleAttribute('data-loading', false)
  }

  storeLoginEmail(email) {
    localStorage.setItem('login_email', email)
  }

  async fetchWebAuthnOptions(email) {
    const searchParams = new URLSearchParams()
    searchParams.set('email', email)
    if (this.requireWebauthnPreferenceValue) {
      searchParams.set('require_webauthn_preference', true) // Only continue if the user prefers WebAuthn for this session
    }

    const options = await fetch(
      `/users/webauthn/auth_options?${searchParams}`
    ).then(r => {
      if (!r.ok) throw new Error("User doesn't have WebAuthn enabled")

      return r.json()
    })

    return options
  }
}
