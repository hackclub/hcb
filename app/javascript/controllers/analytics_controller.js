import { Controller } from '@hotwired/stimulus'
import ahoy from 'ahoy.js'
import { captureEvent } from '../posthog'

export default class extends Controller {
  static values = {
    eventName: String,
  }

  track() {
    ahoy.track(this.eventNameValue)
    captureEvent(this.eventNameValue)
  }
}
