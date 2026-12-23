import posthog from 'posthog-js'

let initialized = false
let identifiedUserId = null

function isIdentified() {
  return identifiedUserId !== null || Boolean(posthog._isIdentified?.())
}

function readConfig() {
  const meta = document.querySelector('meta[name="posthog-config"]')
  if (!meta?.content) return null

  try {
    return JSON.parse(meta.content)
  } catch {
    return null
  }
}

function syncPosthog() {
  const config = readConfig()

  if (!config) {
    if (initialized) {
      posthog.stopSessionRecording()
      posthog.reset()
      posthog.opt_out_capturing()
      identifiedUserId = null
    }
    return
  }

  if (!initialized) {
    posthog.init(config.apiKey, {
      api_host: `${window.location.origin}${config.apiHost}`,
      ui_host: config.uiHost,
      person_profiles: 'identified_only',
      capture_pageview: false,
      capture_pageleave: true,
      disable_session_recording: false,
      autocapture: {
        css_selector_ignorelist: [
          '.ph-no-autocapture',
          '[data-ph-no-autocapture]',
          '.ph-mask',
        ],
      },
      rageclick: {
        css_selector_ignorelist: ['.ph-no-rageclick', '.ph-mask'],
      },
      session_recording: {
        maskAllInputs: true,
        maskTextClass: 'ph-mask',
        blockClass: 'ph-no-capture',
        maskAttributeFn: (name, value, element) => {
          if (
            name === 'data-clipboard-text-value' &&
            element?.closest?.('.ph-mask')
          ) {
            return '***'
          }
          return value
        },
      },
    })
    initialized = true
  }

  if (config.user?.id) {
    if (isIdentified() && posthog.get_distinct_id() !== config.user.id) {
      posthog.reset()
      identifiedUserId = null
    }
  } else if (isIdentified()) {
    posthog.reset()
    identifiedUserId = null
  }

  if (posthog.has_opted_out_capturing()) {
    posthog.opt_in_capturing()
    posthog.startSessionRecording()
  }

  if (config.user?.id) {
    posthog.identify(config.user.id, {
      name: config.user.name,
      email: config.user.email,
      admin: config.user.admin,
      auditor: config.user.auditor,
    })
    identifiedUserId = config.user.id
  }

  posthog.capture('$pageview', {
    $current_url: window.location.href,
  })
}

export function startPosthog() {
  document.addEventListener('turbo:load', syncPosthog)
}

export function captureEvent(name, properties = {}) {
  if (initialized && !posthog.has_opted_out_capturing()) {
    posthog.capture(name, properties)
  }
}

export { posthog }
