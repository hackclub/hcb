import posthog from 'posthog-js'

const DENIED_PROPERTIES = [
  '$referrer',
  '$initial_referrer',
  '$session_entry_referrer',
  '$referring_domain',
  '$initial_referring_domain',
  '$session_entry_referring_domain',
  '$search_engine',
  '$initial_search_engine',
  '$session_entry_search_engine',
  'ph_keyword',
  '$initial_ph_keyword',
  'title',
  '$title',
]

const PERSISTED_REFERRER_KEYS = [
  '$initial_person_info',
  '$initial_referrer_info',
  '$initial_campaign_params',
  '$referrer',
  '$referring_domain',
  '$search_engine',
  'ph_keyword',
]

const URL_PROPERTIES = [
  '$current_url',
  '$initial_current_url',
  '$session_entry_url',
  '$external_click_url',
]

const PATHNAME_PROPERTIES = [
  '$pathname',
  '$initial_pathname',
  '$session_entry_pathname',
  '$prev_pageview_pathname',
]

const REPLAY_BLOCK_SELECTOR = [
  'meta[name="csrf-token"]',
  'meta[name="csp-nonce"]',
  'meta[name="posthog-config"]',
  'turbo-cable-stream-source',
].join(', ')

const URL_ATTRIBUTES = new Set([
  'href',
  'src',
  'action',
  'formaction',
  'xlink:href',
  'poster',
])

// Explicit allowlist of non-sensitive visual, structural, and SVG attributes
// needed for faithful rrweb replay rendering. All other attributes (including
// content, signed-stream-name, value, title, alt, placeholder, aria-label,
// nonce, on*, and arbitrary data-* attributes) are masked to '***'.
const SAFE_REPLAY_ATTRIBUTES = new Set([
  'class',
  'id',
  'dir',
  'lang',
  'role',
  'tabindex',
  'hidden',
  'open',
  'disabled',
  'checked',
  'selected',
  'multiple',
  'readonly',
  'required',
  'colspan',
  'rowspan',
  'scope',
  'headers',
  'type',
  'name',
  'for',
  'method',
  'target',
  'rel',
  'media',
  'charset',
  'crossorigin',
  'as',
  'sizes',
  'width',
  'height',
  'loading',
  'decoding',
  'draggable',
  'inert',
  'popover',
  'slot',
  'part',
  'is',
  // Visual CSS data-* selectors used in app/assets/stylesheets
  'data-dark',
  'data-active',
  'data-nav-group-header',
  'data-tabs-target',
  'data-state',
  'data-open',
  // Safe boolean and structural ARIA attributes (excludes aria-label/valuetext/etc.)
  'aria-hidden',
  'aria-expanded',
  'aria-selected',
  'aria-current',
  'aria-disabled',
  'aria-checked',
  'aria-pressed',
  'aria-controls',
  'aria-haspopup',
  'aria-modal',
  'aria-live',
  'aria-atomic',
  'aria-busy',
  'aria-invalid',
  'aria-required',
  'aria-readonly',
  'aria-orientation',
  'aria-sort',
  'aria-level',
  'aria-posinset',
  'aria-setsize',
  'aria-colcount',
  'aria-rowcount',
  'aria-colindex',
  'aria-rowindex',
  'aria-owns',
  'aria-activedescendant',
  'aria-labelledby',
  'aria-describedby',
  // rrweb generated layout/scroll/media attributes (needed for faithful replay)
  'rr_width',
  'rr_height',
  'rr_left',
  'rr_top',
  'rr_position',
  'rr_transform',
  'rr_display',
  'rr_scrollleft',
  'rr_scrolltop',
  'rr_mediastate',
  'rr_open_mode',
  // SVG geometry and paint attributes
  'viewbox',
  'xmlns',
  'fill',
  'stroke',
  'stroke-width',
  'stroke-linecap',
  'stroke-linejoin',
  'stroke-dasharray',
  'stroke-dashoffset',
  'stroke-opacity',
  'fill-opacity',
  'fill-rule',
  'clip-rule',
  'opacity',
  'd',
  'cx',
  'cy',
  'r',
  'rx',
  'ry',
  'x',
  'y',
  'x1',
  'y1',
  'x2',
  'y2',
  'points',
  'transform',
  'preserveaspectratio',
  'focusable',
  'offset',
  'stop-color',
  'stop-opacity',
  'gradientunits',
  'gradienttransform',
  'clip-path',
  'mask',
  'filter',
  'vector-effect',
  'pathlength',
  'marker-start',
  'marker-mid',
  'marker-end',
])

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

const STATIC_USER_SEGMENTS = new Set([
  'auth',
  'logout',
  'logout_session',
  'wrapped',
  'webauthn',
  'toggle_pretend_is_not_admin',
  'start_sms_auth_verification',
  'complete_sms_auth_verification',
  'exchange_login_code',
  'login_code',
])

const PUBLIC_DONATION_SEGMENTS = new Set([
  'start',
  'qr',
  'jwks',
  'export',
  'export_donors',
])

const SAFE_REPLAY_ASSET_PATH_PATTERN =
  /^\/(?:assets|packs|images|icons|fonts|vite|builds|favicon)(?:\/|\.|$)/i

const SAFE_REPLAY_ASSET_HOSTS = new Set([
  'fonts.googleapis.com',
  'fonts.gstatic.com',
  'assets.hackclub.com',
  'icons.hackclub.com',
  'cdn.hackclub.com',
  'cdnjs.cloudflare.com',
  'cdn.jsdelivr.net',
  'unpkg.com',
])

const TOKEN_PATH_PREFIXES = new Set([
  'invites',
  'invitations',
  'invite_links',
  'card_grants',
  'recurring',
  'recurring_donations',
  'applications',
  'contacts',
  'contracts',
  'emburse_cards',
])

const REVOKED_STORAGE_KEY = 'hcb_posthog_revoked'
const STATE_STORAGE_KEY = 'hcb_posthog_state'

const seenQueryParams = new Set(BASE_PERSONAL_DATA_QUERY_PARAMS)
const consumedCompletedActionIds = new Set()
const wrappedPersistences = new WeakSet()

let initialized = false
let identifiedUserId = null
let activeStateToken = null
let currentPageContext = null
let revokedUntilFreshResponse = false

function isIdentified() {
  return identifiedUserId !== null || Boolean(posthog._isIdentified?.())
}

function setRevokedFlag(revoked) {
  try {
    if (revoked) {
      window.sessionStorage?.setItem(REVOKED_STORAGE_KEY, '1')
    } else {
      window.sessionStorage?.removeItem(REVOKED_STORAGE_KEY)
    }
  } catch {
    // Ignore storage access errors in restricted browsing contexts
  }
}

function isRevokedFlagSet() {
  try {
    return window.sessionStorage?.getItem(REVOKED_STORAGE_KEY) === '1'
  } catch {
    return false
  }
}

function broadcastStateToken(state) {
  if (!state || state === 'anon') return
  try {
    if (window.localStorage?.getItem(STATE_STORAGE_KEY) !== state) {
      window.localStorage?.setItem(STATE_STORAGE_KEY, state)
    }
  } catch {
    // Ignore storage access errors in restricted browsing contexts
  }
}

function readBroadcastStateToken() {
  try {
    return window.localStorage?.getItem(STATE_STORAGE_KEY) ?? null
  } catch {
    return null
  }
}

function clearTurboCache() {
  try {
    window.Turbo?.cache?.clear?.()
  } catch {
    // Ignore if Turbo cache is unavailable
  }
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
  if (changed && initialized) {
    posthog.set_config({
      custom_personal_data_properties: Array.from(seenQueryParams),
    })
  }
}

function isRouteTemplateParam(segment) {
  return typeof segment === 'string' && segment.startsWith(':')
}

export function sanitizePath(rawPath) {
  if (typeof rawPath !== 'string' || !rawPath) return rawPath

  if (/^\/(?:rails\/active_storage|storage)(?:\/|$)/i.test(rawPath)) {
    const prefix = rawPath.toLowerCase().startsWith('/storage')
      ? '/storage'
      : '/rails/active_storage'
    return `${prefix}/[redacted]`
  }

  // Redact bearer tokens, signed IDs, and PII slugs at any path depth
  let path = rawPath.replace(
    /(\/(?:invites|invitations|invite_links|recurring|recurring_donations|applications|contacts|emburse_cards)\/)(?!:|new(?:\/|$))([^/?#]+)/gi,
    '$1[redacted]'
  )

  const segments = path.split('/')
  // segments[0] is '' for leading-slash paths
  const first = segments[1]?.toLowerCase()

  if (first === 'donations' && segments.length >= 3 && segments[2]) {
    const second = segments[2].toLowerCase()
    if (!PUBLIC_DONATION_SEGMENTS.has(second)) {
      if (segments.length >= 4 && segments[3]) {
        // /donations/:event_name/:donation(/finished)
        if (!isRouteTemplateParam(segments[3])) segments[3] = '[redacted]'
      } else if (!isRouteTemplateParam(segments[2])) {
        // /donations/:id
        segments[2] = '[redacted]'
      }
      return segments.join('/')
    }
  }

  if (first === 'users' && segments.length >= 3 && segments[2]) {
    const second = segments[2].toLowerCase()
    if (
      !STATIC_USER_SEGMENTS.has(second) &&
      !isRouteTemplateParam(segments[2])
    ) {
      segments[2] = '[redacted]'
      return segments.join('/')
    }
  }

  if (first === 'contracts' && segments.length >= 3 && segments[2]) {
    if (segments[2].toLowerCase() === 'parties') {
      if (
        segments.length >= 4 &&
        segments[3] &&
        !isRouteTemplateParam(segments[3])
      ) {
        segments[3] = '[redacted]'
      }
    } else if (!isRouteTemplateParam(segments[2])) {
      segments[2] = '[redacted]'
    }
    return segments.join('/')
  }

  if (
    TOKEN_PATH_PREFIXES.has(first) &&
    segments.length >= 3 &&
    segments[2] &&
    !isRouteTemplateParam(segments[2])
  ) {
    segments[2] = '[redacted]'
    return segments.join('/')
  }

  return path
}

function redactedQueryString(search) {
  if (typeof search !== 'string' || !search || search === '?') return ''

  try {
    const params = new URLSearchParams(search)
    const keys = Array.from(params.keys())
    if (keys.length === 0) return ''
    return `?${keys.map(key => `${encodeURIComponent(key)}=[redacted]`).join('&')}`
  } catch {
    return ''
  }
}

export function sanitizeUrl(rawUrl) {
  if (typeof rawUrl !== 'string' || !rawUrl) return rawUrl

  const trimmed = rawUrl.trim()
  if (/^mailto:/i.test(trimmed)) return 'mailto:[redacted]'
  if (/^tel:/i.test(trimmed)) return 'tel:[redacted]'
  if (/^(data|javascript|blob):/i.test(trimmed)) return '[redacted]'

  try {
    const origin =
      typeof window !== 'undefined' && window.location?.origin
        ? window.location.origin
        : 'https://hcb.hackclub.com'
    const parsed = new URL(trimmed, origin)
    const isAbsolute = /^[a-zA-Z][a-zA-Z\d+\-.]*:/.test(trimmed)

    // Strip path, query, and fragment on non-allowlisted external origins (e.g. signing links)
    if (
      parsed.origin !== origin &&
      !SAFE_REPLAY_ASSET_HOSTS.has(parsed.hostname.toLowerCase())
    ) {
      return `${parsed.origin}/[redacted]`
    }

    const cleanPath = sanitizePath(parsed.pathname)
    const cleanQuery = redactedQueryString(parsed.search)
    const base = isAbsolute ? `${parsed.origin}${cleanPath}` : cleanPath
    return `${base}${cleanQuery}`
  } catch {
    return sanitizePath(trimmed.split(/[?#]/)[0])
  }
}

export function sanitizeReplayAssetUrl(rawUrl) {
  if (typeof rawUrl !== 'string' || !rawUrl) return rawUrl

  const trimmed = rawUrl.trim()
  if (trimmed.includes('\\')) return '[redacted]'
  if (/^#[a-zA-Z0-9_-]+$/.test(trimmed)) return trimmed
  if (/^(mailto|tel|data|javascript|blob):/i.test(trimmed)) return '[redacted]'

  try {
    const origin =
      typeof window !== 'undefined' && window.location?.origin
        ? window.location.origin
        : 'https://hcb.hackclub.com'
    const parsed = new URL(trimmed, origin)
    const isAbsolute = /^[a-zA-Z][a-zA-Z\d+\-.]*:/.test(trimmed)

    if (parsed.origin === origin) {
      if (!SAFE_REPLAY_ASSET_PATH_PATTERN.test(parsed.pathname)) {
        return '[redacted]'
      }
      return isAbsolute ? `${parsed.origin}${parsed.pathname}` : parsed.pathname
    }

    if (SAFE_REPLAY_ASSET_HOSTS.has(parsed.hostname.toLowerCase())) {
      return `${parsed.origin}${parsed.pathname}`
    }

    return '[redacted]'
  } catch {
    return '[redacted]'
  }
}

export function redactUrlQueryValues(rawUrl) {
  return sanitizeUrl(rawUrl)
}

function currentAnalyticsPathname() {
  if (currentPageContext?.route) return currentPageContext.route
  if (typeof window !== 'undefined' && window.location?.pathname) {
    return sanitizePath(window.location.pathname)
  }
  return ''
}

function currentAnalyticsUrl() {
  if (typeof window === 'undefined' || !window.location?.origin) {
    return currentAnalyticsPathname()
  }
  const pathname = currentAnalyticsPathname()
  const query = redactedQueryString(window.location.search)
  return `${window.location.origin}${pathname}${query}`
}

function sanitizeEventUrl(rawUrl, preferCurrentRoute = false) {
  if (typeof rawUrl !== 'string' || !rawUrl) return rawUrl

  if (
    preferCurrentRoute &&
    currentPageContext?.route &&
    typeof window !== 'undefined' &&
    window.location?.origin
  ) {
    try {
      const parsed = new URL(rawUrl, window.location.origin)
      if (
        parsed.origin === window.location.origin &&
        parsed.pathname === window.location.pathname
      ) {
        return `${parsed.origin}${currentPageContext.route}${redactedQueryString(parsed.search)}`
      }
    } catch {
      // Fall through to generic URL sanitization
    }
  }

  return sanitizeUrl(rawUrl)
}

function sanitizeEventPathname(rawPath, preferCurrentRoute = false) {
  if (typeof rawPath !== 'string' || !rawPath) return rawPath

  if (
    preferCurrentRoute &&
    currentPageContext?.route &&
    typeof window !== 'undefined' &&
    rawPath === window.location?.pathname
  ) {
    return currentPageContext.route
  }

  return sanitizePath(rawPath)
}

function sanitizeElementStruct(element) {
  if (!element || typeof element !== 'object') return null

  const clean = {}
  if (typeof element.tag_name === 'string') clean.tag_name = element.tag_name
  if (typeof element.nth_child === 'number') clean.nth_child = element.nth_child
  if (typeof element.nth_of_type === 'number') {
    clean.nth_of_type = element.nth_of_type
  }
  return clean
}

function buildSafeElementsChain(elements) {
  return elements
    .filter(el => el && typeof el.tag_name === 'string')
    .map(el => {
      const parts = [el.tag_name]
      if (typeof el.nth_child === 'number') {
        parts.push(`nth-child="${el.nth_child}"`)
      }
      if (typeof el.nth_of_type === 'number') {
        parts.push(`nth-of-type="${el.nth_of_type}"`)
      }
      return parts.join(':')
    })
    .join(';')
}

function sanitizeRecord(record) {
  if (!record || typeof record !== 'object') return

  for (const prop of DENIED_PROPERTIES) {
    delete record[prop]
  }

  for (const prop of URL_PROPERTIES) {
    if (typeof record[prop] === 'string') {
      record[prop] = sanitizeEventUrl(record[prop], prop === '$current_url')
    }
  }

  for (const prop of PATHNAME_PROPERTIES) {
    if (typeof record[prop] === 'string') {
      record[prop] = sanitizeEventPathname(
        record[prop],
        prop === '$pathname' || prop === '$prev_pageview_pathname'
      )
    }
  }
}

function sanitizeHeatmapData(heatmapData) {
  if (!heatmapData || typeof heatmapData !== 'object') return heatmapData

  const sanitized = {}
  for (const [url, entries] of Object.entries(heatmapData)) {
    const cleanUrl = sanitizeEventUrl(url, true)
    if (Array.isArray(sanitized[cleanUrl]) && Array.isArray(entries)) {
      sanitized[cleanUrl] = sanitized[cleanUrl].concat(entries)
    } else {
      sanitized[cleanUrl] = entries
    }
  }
  return sanitized
}

export function sanitizeEvent(event) {
  if (!event) return event

  if (event.properties) {
    if (event.properties.org_id === null) {
      delete event.properties.org_id
    }

    if (Array.isArray(event.properties.$elements)) {
      const cleanElements = event.properties.$elements
        .map(sanitizeElementStruct)
        .filter(Boolean)
      event.properties.$elements = cleanElements
      if (typeof event.properties.$elements_chain === 'string') {
        event.properties.$elements_chain = buildSafeElementsChain(cleanElements)
      }
    } else if (typeof event.properties.$elements_chain === 'string') {
      // Never retain raw attribute chains if structured $elements are absent
      delete event.properties.$elements_chain
    }

    if (event.properties.$heatmap_data) {
      event.properties.$heatmap_data = sanitizeHeatmapData(
        event.properties.$heatmap_data
      )
    }
  }

  sanitizeRecord(event.properties)
  sanitizeRecord(event.$set)
  sanitizeRecord(event.$set_once)
  sanitizeRecord(event.properties?.$set)
  sanitizeRecord(event.properties?.$set_once)

  return event
}

function sanitizeStyleAttribute(value) {
  if (!/url\s*\(/i.test(value)) return value

  let out = ''
  let i = 0
  const len = value.length
  const urlStart = /url\s*\(/gi

  while (i < len) {
    urlStart.lastIndex = i
    const match = urlStart.exec(value)
    if (!match) {
      out += value.slice(i)
      break
    }

    out += value.slice(i, match.index)
    let j = match.index + match[0].length
    while (j < len && /\s/.test(value[j])) j += 1

    let rawUrl = ''
    if (j < len && (value[j] === '"' || value[j] === "'")) {
      const quote = value[j]
      j += 1
      const start = j
      let closed = false
      while (j < len) {
        if (value[j] === '\\' && j + 1 < len) {
          j += 2
          continue
        }
        if (value[j] === quote) {
          rawUrl = value.slice(start, j)
          j += 1
          closed = true
          break
        }
        j += 1
      }
      if (!closed) return ''
      while (j < len && /\s/.test(value[j])) j += 1
      if (j >= len || value[j] !== ')') return ''
      j += 1
    } else {
      const start = j
      let closed = false
      while (j < len) {
        if (value[j] === '\\' && j + 1 < len) {
          j += 2
          continue
        }
        if (value[j] === '(') return ''
        if (value[j] === ')') {
          rawUrl = value.slice(start, j).trim()
          j += 1
          closed = true
          break
        }
        j += 1
      }
      if (!closed) return ''
    }

    out += `url("${sanitizeReplayAssetUrl(rawUrl)}")`
    i = j
  }

  return out
}

export function maskReplayAttribute(name, value, element) {
  if (typeof value !== 'string') return value

  const lowerName = name.toLowerCase()

  if (lowerName === 'href') {
    if (element?.tagName === 'LINK') {
      return sanitizeReplayAssetUrl(value)
    }
    if (element?.tagName?.toLowerCase() === 'use') {
      return sanitizeReplayAssetUrl(value)
    }
    return '#'
  }

  if (lowerName === 'action' || lowerName === 'formaction') {
    return '[redacted]'
  }

  if (URL_ATTRIBUTES.has(lowerName)) {
    return sanitizeReplayAssetUrl(value)
  }

  if (lowerName === 'style' || lowerName === '_csstext') {
    return sanitizeStyleAttribute(value)
  }

  if (SAFE_REPLAY_ATTRIBUTES.has(lowerName)) {
    return value
  }

  return '***'
}

export function maskCapturedNetworkRequest(request) {
  if (!request || typeof request !== 'object') return request

  const safeRequest = { ...request }
  delete safeRequest.requestHeaders
  delete safeRequest.responseHeaders
  delete safeRequest.requestBody
  delete safeRequest.responseBody

  if (typeof safeRequest.name === 'string') {
    safeRequest.name = sanitizeEventUrl(safeRequest.name, true)
  }

  return safeRequest
}

function sanitizeClientSessionPropsEntry(entry) {
  if (!entry || typeof entry !== 'object') return entry

  const rawProps = entry.props
  if (!rawProps || typeof rawProps !== 'object') return entry

  const cleanProps = {
    ...rawProps,
    r: '$direct',
  }
  if (typeof rawProps.u === 'string') {
    cleanProps.u = sanitizeEventUrl(rawProps.u, true)
  }
  return {
    ...entry,
    props: cleanProps,
  }
}

function hardenPersistence(ph) {
  const persistences = [ph.persistence, ph.sessionPersistence].filter(Boolean)

  for (const store of persistences) {
    for (const key of PERSISTED_REFERRER_KEYS) {
      store.unregister?.(key)
    }

    if (store.props?.$client_session_props) {
      store.props.$client_session_props = sanitizeClientSessionPropsEntry(
        store.props.$client_session_props
      )
      store.save?.()
    }

    if (!wrappedPersistences.has(store)) {
      const sanitizePersistedProps = props => {
        if (!props || typeof props !== 'object') return props
        const next = { ...props }
        for (const key of PERSISTED_REFERRER_KEYS) {
          delete next[key]
        }
        if (next.$client_session_props) {
          next.$client_session_props = sanitizeClientSessionPropsEntry(
            next.$client_session_props
          )
        }
        return next
      }

      if (typeof store.register === 'function') {
        const originalRegister = store.register.bind(store)
        store.register = (props, days) =>
          originalRegister(sanitizePersistedProps(props), days)
      }

      if (typeof store.register_once === 'function') {
        const originalRegisterOnce = store.register_once.bind(store)
        store.register_once = (props, defaultValue, days) =>
          originalRegisterOnce(
            sanitizePersistedProps(props),
            defaultValue,
            days
          )
      }

      wrappedPersistences.add(store)
    }
  }
}

function readMetaContent(name, root = document) {
  return root.querySelector?.(`meta[name="${name}"]`)?.content ?? null
}

function readStateToken(root = document) {
  return readMetaContent('posthog-state', root)
}

function readConfig(root = document) {
  const raw = readMetaContent('posthog-config', root)
  if (!raw) return null

  try {
    return JSON.parse(raw)
  } catch {
    return null
  }
}

function stripCompletedActionFromMeta(root = document) {
  const meta = root.querySelector?.('meta[name="posthog-config"]')
  if (!meta?.content) return

  try {
    const parsed = JSON.parse(meta.content)
    if (parsed && 'completedAction' in parsed) {
      delete parsed.completedAction
      meta.content = JSON.stringify(parsed)
    }
  } catch {
    // Ignore malformed config
  }
}

function removeConfigMeta(root = document) {
  const meta = root.querySelector?.('meta[name="posthog-config"]')
  meta?.remove()
}

function teardownPosthog({
  clearCache = true,
  markRevoked = false,
  broadcastState = null,
  stripMeta = false,
} = {}) {
  const wasTracking = initialized || activeStateToken !== null
  const prevSharedState = readBroadcastStateToken()
  const shouldClearCache =
    clearCache &&
    (wasTracking || (prevSharedState !== null && prevSharedState !== 'off'))

  if (markRevoked) {
    setRevokedFlag(true)
    revokedUntilFreshResponse = true
  }
  if (stripMeta) removeConfigMeta()
  if (broadcastState) broadcastStateToken(broadcastState)
  if (shouldClearCache) clearTurboCache()

  currentPageContext = null
  activeStateToken = null

  if (initialized) {
    posthog.stopSessionRecording()
    posthog.reset()
    posthog.opt_out_capturing()
    identifiedUserId = null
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
    // Explicitly null org_id when absent so a completed redirect action never
    // inherits the destination page's org_id super-property (stripped in before_send).
    org_id: routeContext.org_id ?? null,
    ...extra,
  }

  posthog.capture('admin_action', props)
}

function handleTurboBeforeRender() {
  const nextState = readStateToken()
  const nextConfig = readConfig()

  if (
    !nextConfig ||
    (activeStateToken !== null && nextState !== activeStateToken)
  ) {
    teardownPosthog({
      clearCache: true,
      markRevoked: !nextConfig,
      broadcastState: nextState || 'off',
    })
  }
}

function handleTurboBeforeCache() {
  stripCompletedActionFromMeta()
}

function handlePageShow(event) {
  if (!event.persisted) return

  const sharedState = readBroadcastStateToken()
  const pageState = readStateToken()
  if (
    isRevokedFlagSet() ||
    sharedState === 'off' ||
    (sharedState && pageState && sharedState !== pageState)
  ) {
    teardownPosthog({ clearCache: true, markRevoked: true })
  }
}

function handleStorageEvent(event) {
  if (event.key !== STATE_STORAGE_KEY) return
  if (activeStateToken === 'anon') return

  const nextState = event.newValue
  if (
    nextState === 'off' ||
    (activeStateToken !== null && nextState && nextState !== activeStateToken)
  ) {
    teardownPosthog({
      clearCache: true,
      markRevoked: true,
      // Remove stale meta[name="posthog-config"] immediately so a later
      // promoted frame visit cannot re-identify under the previous account.
      stripMeta: true,
    })
  }
}

function handleTurboFetchResponse(event) {
  const fetchResponse = event.detail?.fetchResponse
  if (!fetchResponse) return

  const isPrefetchResponse =
    fetchResponse.response?.headers?.get('X-HCB-Prefetch') === '1'

  // Ignore only the speculative hover prefetch fired on the <a> element.
  // When the user clicks and Turbo reuses the cached response for a visit
  // (<html>) or frame (<turbo-frame>), event.target is no longer <a> and
  // X-HCB-PostHog-State is enforced before render.
  if (event.target?.tagName === 'A' && isPrefetchResponse) {
    return
  }

  // Enforce server-authoritative consent/identity transitions before Turbo
  // renders an incoming Turbo Frame, Turbo Stream, or Turbo Drive response.
  const serverState = fetchResponse.response?.headers?.get(
    'X-HCB-PostHog-State'
  )
  if (serverState) {
    const sharedState = readBroadcastStateToken()
    const stalePrefetch =
      isPrefetchResponse &&
      (revokedUntilFreshResponse ||
        sharedState === 'off' ||
        (sharedState && serverState !== sharedState))

    if (
      stalePrefetch ||
      serverState === 'off' ||
      (activeStateToken !== null && serverState !== activeStateToken)
    ) {
      teardownPosthog({
        clearCache: true,
        markRevoked: true,
        broadcastState: stalePrefetch ? null : serverState,
        // Promoted frame visits (data-turbo-action="advance") keep the existing
        // document.head; remove stale config so the subsequent turbo:load cannot
        // re-enable recording from the previous page's meta tag.
        stripMeta: true,
      })
      return
    }
    if (!isPrefetchResponse && event.target?.tagName !== 'TURBO-FRAME') {
      revokedUntilFreshResponse = false
    }
  }

  if (!initialized || posthog.has_opted_out_capturing()) return

  const target = event.target
  if (!target) return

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
  const stateToken = readStateToken()

  if (!config || revokedUntilFreshResponse) {
    teardownPosthog({
      clearCache: true,
      markRevoked: !config || revokedUntilFreshResponse,
      broadcastState: stateToken || 'off',
      stripMeta: revokedUntilFreshResponse,
    })
    return
  }

  setRevokedFlag(false)
  if (stateToken) broadcastStateToken(stateToken)
  currentPageContext = config.page ?? null
  activeStateToken = stateToken
  syncPersonalDataParams()

  if (!initialized) {
    posthog.init(config.apiKey, {
      api_host: `${window.location.origin}${config.apiHost}`,
      ui_host: config.uiHost,
      cross_subdomain_cookie: false,
      person_profiles: 'identified_only',
      capture_pageview: false,
      capture_pageleave: true,
      capture_performance: false,
      disable_session_recording: false,
      save_referrer: false,
      save_campaign_params: false,
      disable_capture_url_hashes: true,
      advanced_disable_feature_flags: true,
      advanced_disable_feature_flags_on_first_load: true,
      disable_surveys: true,
      disable_conversations: true,
      disable_product_tours: true,
      disable_web_experiments: true,
      mask_all_text: true,
      mask_all_element_attributes: true,
      mask_personal_data_properties: true,
      custom_personal_data_properties: Array.from(seenQueryParams),
      property_denylist: DENIED_PROPERTIES,
      before_send: sanitizeEvent,
      loaded: hardenPersistence,
      session_recording: {
        maskAllInputs: true,
        maskTextClass: 'ph-mask',
        maskTextSelector: '*',
        blockClass: 'ph-no-capture',
        blockSelector: REPLAY_BLOCK_SELECTOR,
        recordHeaders: false,
        recordBody: false,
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

  hardenPersistence(posthog)

  // Register route super-properties after identity reset and before opt-in /
  // identify so initial $opt_in and $identify carry the current route context.
  syncPageSuperProperties(config.page)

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

  const isStaff = Boolean(config.user?.admin || config.user?.auditor)
  if (isStaff && config.completedAction) {
    const actionId = config.completedAction.id
    const alreadyConsumed = actionId && consumedCompletedActionIds.has(actionId)
    if (!alreadyConsumed) {
      if (actionId) consumedCompletedActionIds.add(actionId)
      captureAdminAction(config.completedAction, 'form')
    }
    stripCompletedActionFromMeta()
  }

  if (isStaff && config.page) {
    captureAdminAction(config.page, 'page')
  }

  posthog.capture('$pageview', {
    $current_url: currentAnalyticsUrl(),
    $pathname: currentAnalyticsPathname(),
    ...pagePropertiesFromContext(config.page),
  })
}

export function startPosthog() {
  document.addEventListener('turbo:before-render', handleTurboBeforeRender)
  document.addEventListener('turbo:before-cache', handleTurboBeforeCache)
  document.addEventListener('turbo:load', syncPosthog)
  document.addEventListener(
    'turbo:before-fetch-response',
    handleTurboFetchResponse
  )
  window.addEventListener('pageshow', handlePageShow)
  window.addEventListener('storage', handleStorageEvent)
}

export function captureEvent(name, properties = {}) {
  if (initialized && !posthog.has_opted_out_capturing()) {
    posthog.capture(name, properties)
  }
}

export { posthog }
