import posthog from 'posthog-js'

const URL_PROPERTIES = [
  '$current_url',
  '$referrer',
  '$initial_current_url',
  '$session_entry_url',
  '$external_click_url',
]

let initialized = false
let identifiedUserId = null

function isIdentified() {
  return identifiedUserId !== null || Boolean(posthog._isIdentified?.())
}

export function redactUrlQueryValues(rawUrl) {
  if (typeof rawUrl !== 'string' || !rawUrl.includes('?')) return rawUrl

  try {
    const parsed = new URL(rawUrl, window.location.origin)
    if (!parsed.search) return rawUrl

    const redactedParams = Array.from(parsed.searchParams.keys())
      .map(key => `${encodeURIComponent(key)}=[redacted]`)
      .join('&')

    const isAbsolute = /^[a-zA-Z][a-zA-Z\d+\-.]*:/.test(rawUrl)
    const base = isAbsolute
      ? `${parsed.origin}${parsed.pathname}`
      : parsed.pathname
    return `${base}?${redactedParams}${parsed.hash}`
  } catch {
    return rawUrl.split('?')[0]
  }
}

function redactUrlProperties(record) {
  if (!record || typeof record !== 'object') return

  for (const prop of URL_PROPERTIES) {
    if (typeof record[prop] === 'string') {
      record[prop] = redactUrlQueryValues(record[prop])
    }
  }
}

export function sanitizeEvent(event) {
  if (!event) return event

  redactUrlProperties(event.properties)
  redactUrlProperties(event.$set)
  redactUrlProperties(event.$set_once)
  redactUrlProperties(event.properties?.$set)
  redactUrlProperties(event.properties?.$set_once)

  if (Array.isArray(event.properties?.$elements)) {
    for (const element of event.properties.$elements) {
      if (typeof element?.attr__href === 'string') {
        element.attr__href = redactUrlQueryValues(element.attr__href)
      }
    }
  }

  return event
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

function captureAdminAction(routeContext, via, extra = {}) {
  if (!routeContext?.controller || !routeContext?.action) return

  posthog.capture('admin_action', {
    controller: routeContext.controller,
    action: routeContext.action,
    method: routeContext.method,
    route: routeContext.route,
    via,
    ...extra,
  })
}

function handleTurboFetchResponse(event) {
  if (!initialized || posthog.has_opted_out_capturing()) return

  const target = event.target
  const fetchResponse = event.detail?.fetchResponse
  if (!target || !fetchResponse) return

  let via = null
  const extra = {}

  if (target.tagName === 'TURBO-FRAME') {
    via = 'turbo_frame'
    if (target.id) extra.turbo_frame = target.id
  } else if (target.tagName === 'FORM' && !fetchResponse.redirected) {
    via = 'form'
  } else {
    return
  }

  const header = fetchResponse.response?.headers?.get('X-HCB-Route')
  if (!header) return

  try {
    captureAdminAction(JSON.parse(header), via, extra)
  } catch {
    // Ignore malformed route headers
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
      mask_all_text: true,
      autocapture: {
        element_attribute_ignorelist: ['data-clipboard-text-value', 'value'],
      },
      before_send: sanitizeEvent,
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

  if (config.completedAction) {
    captureAdminAction(config.completedAction, 'form')
  }

  if (config.route) {
    captureAdminAction(config.route, 'page')
  }

  posthog.capture('$pageview', {
    $current_url: redactUrlQueryValues(window.location.href),
  })
}

export function startPosthog() {
  document.addEventListener('turbo:load', syncPosthog)
  document.addEventListener(
    'turbo:before-fetch-response',
    handleTurboFetchResponse
  )
}

export function captureEvent(name, properties = {}) {
  if (initialized && !posthog.has_opted_out_capturing()) {
    posthog.capture(name, properties)
  }
}

export { posthog }
