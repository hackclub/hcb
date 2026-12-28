import { Controller } from '@hotwired/stimulus'
import JSConfetti from 'js-confetti'

let jsConfetti
let confettiContainer

function confetti() {
  if (!confettiContainer) {
    // Keep the ph-no-capture wrapper 0x0 so PostHog Session Replay drops the
    // full-screen canvas without drawing a viewport-sized placeholder.
    confettiContainer = document.createElement('div')
    confettiContainer.className = 'ph-no-capture'
    confettiContainer.style.cssText =
      'position:fixed;top:0;left:0;width:0;height:0;pointer-events:none;z-index:1000'

    const canvas = document.createElement('canvas')
    canvas.style.cssText =
      'position:fixed;top:0;left:0;width:100%;height:100%;z-index:1000;pointer-events:none'
    confettiContainer.append(canvas)
    document.body.append(confettiContainer)

    jsConfetti = new JSConfetti({ canvas })
  } else if (!confettiContainer.isConnected) {
    document.body.append(confettiContainer)
  }

  return jsConfetti
}

export default class extends Controller {
  static values = {
    emojis: String,
    auto: { type: Boolean, default: false },
  }

  connect() {
    // Let the page settle before firing, so the confetti isn't half-offscreen.
    if (this.autoValue) this.timeout = setTimeout(() => this.party(), 100)
  }

  disconnect() {
    clearTimeout(this.timeout)
  }

  party() {
    if (this.emojisValue) {
      confetti().addConfetti({ emojis: this.emojisValue.split(',') })
    } else {
      confetti().addConfetti()
    }
  }
}
