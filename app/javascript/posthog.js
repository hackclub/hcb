import posthog from 'posthog-js'

const URL_PROPERTIES = [
  '$current_url',
  '$referrer',
  '$initial_current_url',
  '$initial_referrer',
  '$session_entry_url',
  '$external_click_url',
]

const BASE_PERSONAL_DATA_QUERY_PARAMS = [
  'q',
  'query',
  'search',
  's',
  'email',
  'name',
  'full_name',
  'first_name',
  'last_name',
  'phone',
  'address',
  'message',
  'memo',
  'note',
  'notes',
  'description',
  'amount',
  'recipient',
  'donor',
  'user',
  'token',
  'code',
  'invite',
  'secret',
  'key',
  'signature',
  'return_to',
  'redirect_uri',
  'account_number',
  'routing_number',
  'iban',
  'bic',
  'swift',
  'ssn',
  'tin',
  'ein',
  'card',
  'utm_term',
]

const IGNORED_AUTOCAPTURE_ATTRIBUTES = [
  'aria-label',
  'title',
  'placeholder',
  'alt',
  'data-clipboard-text-value',
  'value',
]

const IGNORED_AUTOCAPTURE_ATTRIBUTE_SET = new Set(
  IGNORED_AUTOCAPTURE_ATTRIBUTES
)

const SAFE_DATA_ATTRIBUTES = new Set([
  'data-controller',
  'data-action',
  'data-turbo-frame',
  'data-turbo-method',
  'data-testid',
])

const SAFE_REPLAY_DATA_ATTRIBUTES = new Set([
  ...SAFE_DATA_ATTRIBUTES,
  'data-dark',
])

const URL_ATTRIBUTES = new Set(['href', 'action', 'src', 'formaction'])

const URL_ELEMENT_KEYS = new Set([
  'href',
  'attr__href',
  'attr__action',
  'attr__formaction',
  'attr__src',
])

const REPLAY_MASKED_ATTRIBUTES_IN_PH_MASK = new Set([
  'title',
  'aria-label',
  'placeholder',
  'alt',
])

const seenQueryParams = new Set(BASE_PERSONAL_DATA_QUERY_PARAMS)

let initialized = false
let identifiedUserId = null

function isIdentified() {
  return identifiedUserId !== null || Boolean(posthog._isIdentified?.())
}

function collectUrlParamKeys(rawUrl) {
  if (typeof rawUrl !== 'string' || !rawUrl.includes('?')) return false

  let added = false
  try {
    const parsed = new URL(rawUrl, window.location.origin)
    for (const key of parsed.searchParams.keys()) {
      if (key && !seenQueryParams.has(key)) {
        seenQueryParams.add(key)
        added = true
      }
    }
  } catch {
    // Ignore unparseable URLs
  }
  return added
}

function syncPersonalDataParams() {
  let changed = false
  if (typeof window !== 'undefined' && window.location?.href) {
    changed = collectUrlParamKeys(window.location.href) || changed
  }
  if (typeof document !== 'undefined' && document.referrer) {
    changed = collectUrlParamKeys(document.referrer) || changed
  }
  if (changed && initialized) {
    posthog.set_config({
      custom_personal_data_properties: Array.from(seenQueryParams),
    })
  }
}

export function redactUrlQueryValues(rawUrl) {
  if (typeof rawUrl !== 'string' || !rawUrl.includes('?')) return rawUrl

  try {
    const origin =
      typeof window !== 'undefined' && window.location?.origin
        ? window.location.origin
        : 'https://hcb.hackclub.com'
    const parsed = new URL(rawUrl, origin)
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

function isSensitiveAttribute(attrName) {
  if (IGNORED_AUTOCAPTURE_ATTRIBUTE_SET.has(attrName)) return true
  if (attrName.startsWith('data-') && !SAFE_DATA_ATTRIBUTES.has(attrName)) {
    return true
  }
  return false
}

export function sanitizeElementsChain(chain) {
  if (typeof chain !== 'string') return chain

  return chain.replace(
    /(attr__[a-zA-Z0-9_-]+|href)="((?:\\.|[^"\\])*)"/g,
    (match, key, value) => {
      if (URL_ELEMENT_KEYS.has(key)) {
        return `${key}="${redactUrlQueryValues(value)}"`
      }
      if (key.startsWith('attr__')) {
        const attrName = key.slice('attr__'.length)
        if (isSensitiveAttribute(attrName)) return ''
      }
      return match
    }
  )
}

function redactUrlProperties(record) {
  if (!record || typeof record !== 'object') return

  for (const prop of URL_PROPERTIES) {
    if (typeof record[prop] === 'string') {
      record[prop] = redactUrlQueryValues(record[prop])
    }
  }
}

function sanitizeHeatmapData(heatmapData) {
  if (!heatmapData || typeof heatmapData !== 'object') return heatmapData

  const sanitized = {}
  for (const [url, entries] of Object.entries(heatmapData)) {
    const redactedUrl = redactUrlQueryValues(url)
    if (Array.isArray(sanitized[redactedUrl]) && Array.isArray(entries)) {
      sanitized[redactedUrl] = sanitized[redactedUrl].concat(entries)
    } else {
      sanitized[redactedUrl] = entries
    }
  }
  return sanitized
}

function sanitizeElement(element) {
  if (!element || typeof element !== 'object') return

  for (const key of Object.keys(element)) {
    if (URL_ELEMENT_KEYS.has(key)) {
      if (typeof element[key] === 'string') {
        element[key] = redactUrlQueryValues(element[key])
      }
    } else if (key.startsWith('attr__')) {
      const attrName = key.slice('attr__'.length)
      if (isSensitiveAttribute(attrName)) {
        delete element[key]
      }
    }
  }
}

export function sanitizeEvent(event) {
  if (!event) return event

  if (event.properties) {
    delete event.properties.title
    delete event.properties.$title

    if (typeof event.properties.$elements_chain === 'string') {
      event.properties.$elements_chain = sanitizeElementsChain(
        event.properties.$elements_chain
      )
    }

    if (Array.isArray(event.properties.$elements)) {
      for (const element of event.properties.$elements) {
        sanitizeElement(element)
      }
    }

    if (event.properties.$heatmap_data) {
      event.properties.$heatmap_data = sanitizeHeatmapData(
        event.properties.$heatmap_data
      )
    }
  }

  redactUrlProperties(event.properties)
  redactUrlProperties(event.$set)
  redactUrlProperties(event.$set_once)
  redactUrlProperties(event.properties?.$set)
  redactUrlProperties(event.properties?.$set_once)

  return event
}

export function maskReplayAttribute(name, value, element) {
  if (typeof value !== 'string') return value

  if (URL_ATTRIBUTES.has(name) && value.includes('?')) {
    return redactUrlQueryValues(value)
  }

  if (
    name === 'value' &&
    element?.tagName === 'INPUT' &&
    element.type?.toLowerCase() === 'hidden'
  ) {
    return '***'
  }

  if (name.startsWith('data-') && !SAFE_REPLAY_DATA_ATTRIBUTES.has(name)) {
    return '***'
  }

  if (
    REPLAY_MASKED_ATTRIBUTES_IN_PH_MASK.has(name) &&
    element?.closest?.('.ph-mask')
  ) {
    return '***'
  }

  return value
}

export function maskCapturedNetworkRequest(request) {
  if (!request || typeof request.name !== 'string') return request

  return {
    ...request,
    name: redactUrlQueryValues(request.name),
  }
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

function pagePropertiesFromContext(pageContext) {
  if (!pageContext) return {}

  const props = {
    controller: pageContext.controller,
    action: pageContext.action,
    route: pageContext.route,
    viewer_role: pageContext.viewer_role,
  }
  if (pageContext.org_id) props.org_id = pageContext.org_id
  return props
}

function syncPageSuperProperties(pageContext) {
  if (!pageContext) return

  posthog.register(pagePropertiesFromContext(pageContext))
  if (!pageContext.org_id) {
    posthog.unregister('org_id')
  }
}

function captureAdminAction(routeContext, via, extra = {}) {
  if (!routeContext?.controller || !routeContext?.action) return

  const props = {
    controller: routeContext.controller,
    action: routeContext.action,
    method: routeContext.method,
    route: routeContext.route,
    viewer_role: routeContext.viewer_role,
    via,
    ...extra,
  }
  if (routeContext.org_id) props.org_id = routeContext.org_id

  posthog.capture('admin_action', props)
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

  syncPersonalDataParams()

  if (!initialized) {
    posthog.init(config.apiKey, {
      api_host: `${window.location.origin}${config.apiHost}`,
      ui_host: config.uiHost,
      cross_subdomain_cookie: false,
      person_profiles: 'identified_only',
      capture_pageview: false,
      capture_pageleave: true,
      disable_session_recording: false,
      mask_all_text: true,
      mask_personal_data_properties: true,
      custom_personal_data_properties: Array.from(seenQueryParams),
      autocapture: {
        element_attribute_ignorelist: IGNORED_AUTOCAPTURE_ATTRIBUTES,
      },
      before_send: sanitizeEvent,
      session_recording: {
        maskAllInputs: true,
        maskTextClass: 'ph-mask',
        maskTextSelector: 'title',
        blockClass: 'ph-no-capture',
        maskAttributeFn: maskReplayAttribute,
        maskCapturedNetworkRequestFn: maskCapturedNetworkRequest,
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

  syncPageSuperProperties(config.page)

  const isStaff = Boolean(config.user?.admin || config.user?.auditor)
  if (isStaff && config.completedAction) {
    captureAdminAction(config.completedAction, 'form')
  }

  if (isStaff && config.page) {
    captureAdminAction(config.page, 'page')
  }

  posthog.capture('$pageview', {
    $current_url: redactUrlQueryValues(window.location.href),
    ...pagePropertiesFromContext(config.page),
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
