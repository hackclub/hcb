import posthog from 'posthog-js'

const STRIPPED_EXACT_PROPERTIES = new Set([
  'title',
  '$title',
  'ph_keyword',
  '$search_engine',
  '$referrer',
  '$referring_domain',
  '$external_click_url',
])

const STRIPPED_PROPERTY_PREFIXES = ['$initial_', '$session_entry_', 'utm_']

const PERSISTED_KEYS_TO_STRIP = [
  '$initial_person_info',
  '$initial_referrer_info',
  '$initial_campaign_params',
  '$referrer',
  '$referring_domain',
  '$search_engine',
  'ph_keyword',
]

const REPLAY_BLOCK_SELECTOR = [
  'input[type="file"]',
  'meta[name="csrf-token"]',
  'meta[name="csp-nonce"]',
  'meta[name="posthog-config"]',
  'turbo-cable-stream-source',
  '[id^="intercom-"]', // support chats
].join(', ')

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

const CSS_URL_FUNCTION_PATTERN = /(?:url|image-set|@import)\s*\(/i

const REPLAY_ASSET_URL_ATTRIBUTES = new Set(['src', 'poster', 'xlink:href'])

// SVG paint/reference attributes allowed only when they do not carry URL functions.
const SAFE_SVG_PAINT_ATTRIBUTES = new Set([
  'fill',
  'stroke',
  'filter',
  'clip-path',
  'mask',
  'marker-start',
  'marker-mid',
  'marker-end',
])

// Explicit allowlist of non-sensitive visual, structural, ARIA, rrweb, and SVG
// attributes needed for faithful replay rendering. Everything else is masked.
const SAFE_REPLAY_ATTRIBUTES = new Set(
  [
    'class id dir lang role tabindex hidden open disabled checked selected',
    'multiple readonly required colspan rowspan scope headers type name for',
    'method target rel media charset crossorigin as sizes width height',
    'loading decoding draggable inert popover slot part is',
    // Visual CSS data-* selectors used in app/assets/stylesheets
    'data-dark data-active data-nav-group-header data-tabs-target data-state data-open',
    // Safe boolean/structural ARIA (excludes aria-label/valuetext/placeholder/etc.)
    'aria-hidden aria-expanded aria-selected aria-current aria-disabled',
    'aria-checked aria-pressed aria-controls aria-haspopup aria-modal',
    'aria-live aria-atomic aria-busy aria-invalid aria-required aria-readonly',
    'aria-orientation aria-sort aria-level aria-posinset aria-setsize',
    'aria-colcount aria-rowcount aria-colindex aria-rowindex aria-owns',
    'aria-activedescendant aria-labelledby aria-describedby',
    // rrweb generated layout/scroll/media attributes
    'rr_width rr_height rr_left rr_top rr_position rr_transform rr_display',
    'rr_scrollleft rr_scrolltop rr_mediastate rr_open_mode',
    // Non-URL SVG geometry and paint attributes
    'viewbox xmlns stroke-width stroke-linecap stroke-linejoin',
    'stroke-dasharray stroke-dashoffset stroke-opacity fill-opacity fill-rule',
    'clip-rule opacity d cx cy r rx ry x y x1 y1 x2 y2 points transform',
    'preserveaspectratio focusable offset stop-color stop-opacity',
    'gradientunits gradienttransform vector-effect pathlength',
  ]
    .join(' ')
    .split(' ')
)

const REVOKED_STORAGE_KEY = 'hcb_posthog_revoked'
const STATE_STORAGE_KEY = 'hcb_posthog_state'

const consumedCompletedActionIds = new Set()
const wrappedPersistences = new WeakSet()

let initialized = false
let identifiedUserId = null
let activeStateToken = null
let currentPageContext = null
let previousAnalyticsPathname = null
let revokedUntilFreshResponse = false

function storageGet(store, key) {
  try {
    return store?.getItem(key) ?? null
  } catch {
    return null
  }
}

function storageSet(store, key, value) {
  try {
    if (value === null) {
      store?.removeItem(key)
    } else if (store?.getItem(key) !== value) {
      store?.setItem(key, value)
    }
  } catch {
    // Ignore storage access errors in restricted browsing contexts
  }
}

function broadcastStateToken(state) {
  if (!state || state === 'anon') return
  storageSet(window.localStorage, STATE_STORAGE_KEY, state)
}

function currentAnalyticsPathname() {
  return currentPageContext?.route || null
}

function currentAnalyticsUrl() {
  const pathname = currentAnalyticsPathname()
  if (!pathname) return null
  return typeof window !== 'undefined' && window.location?.origin
    ? `${window.location.origin}${pathname}`
    : pathname
}

function sanitizeReplayAssetUrl(rawUrl) {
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

function shouldStripProperty(key) {
  if (STRIPPED_EXACT_PROPERTIES.has(key)) return true
  return STRIPPED_PROPERTY_PREFIXES.some(prefix => key.startsWith(prefix))
}

function sanitizeRecord(record) {
  if (!record || typeof record !== 'object') return

  for (const key of Object.keys(record)) {
    if (shouldStripProperty(key)) delete record[key]
  }

  const routeUrl = currentAnalyticsUrl()
  const routePath = currentAnalyticsPathname()

  if ('$current_url' in record) {
    if (routeUrl) record.$current_url = routeUrl
    else delete record.$current_url
  }

  if ('$pathname' in record) {
    if (routePath) record.$pathname = routePath
    else delete record.$pathname
  }

  if ('$prev_pageview_pathname' in record) {
    const prevPath = previousAnalyticsPathname || routePath
    if (prevPath) record.$prev_pageview_pathname = prevPath
    else delete record.$prev_pageview_pathname
  }
}

function sanitizeElements(properties) {
  if (Array.isArray(properties.$elements)) {
    const clean = properties.$elements
      .filter(
        el => el && typeof el === 'object' && typeof el.tag_name === 'string'
      )
      .map(el => {
        const struct = { tag_name: el.tag_name }
        if (typeof el.nth_child === 'number') struct.nth_child = el.nth_child
        if (typeof el.nth_of_type === 'number') {
          struct.nth_of_type = el.nth_of_type
        }
        return struct
      })

    properties.$elements = clean
    if (typeof properties.$elements_chain === 'string') {
      properties.$elements_chain = clean
        .map(el =>
          [
            el.tag_name,
            typeof el.nth_child === 'number' && `nth-child="${el.nth_child}"`,
            typeof el.nth_of_type === 'number' &&
              `nth-of-type="${el.nth_of_type}"`,
          ]
            .filter(Boolean)
            .join(':')
        )
        .join(';')
    }
  } else if (typeof properties.$elements_chain === 'string') {
    delete properties.$elements_chain
  }
}

function sanitizeEvent(event) {
  if (!event) return event

  if (event.properties) {
    if (event.properties.org_id === null) delete event.properties.org_id
    sanitizeElements(event.properties)
  }

  sanitizeRecord(event.properties)
  sanitizeRecord(event.$set)
  sanitizeRecord(event.$set_once)
  sanitizeRecord(event.properties?.$set)
  sanitizeRecord(event.properties?.$set_once)

  return event
}

function maskReplayAttribute(name, value, element) {
  if (typeof value !== 'string') return value

  const lowerName = name.toLowerCase()

  if (lowerName === 'href') {
    const tag = element?.tagName?.toLowerCase()
    return tag === 'link' || tag === 'use' ? sanitizeReplayAssetUrl(value) : '#'
  }

  if (lowerName === 'action' || lowerName === 'formaction') {
    return '[redacted]'
  }

  if (REPLAY_ASSET_URL_ATTRIBUTES.has(lowerName)) {
    return sanitizeReplayAssetUrl(value)
  }

  if (lowerName === 'style' || SAFE_SVG_PAINT_ATTRIBUTES.has(lowerName)) {
    return CSS_URL_FUNCTION_PATTERN.test(value) ? '***' : value
  }

  return SAFE_REPLAY_ATTRIBUTES.has(lowerName) ? value : '***'
}

function maskCapturedNetworkRequest(request) {
  if (!request || typeof request !== 'object') return request

  const safeRequest = { ...request }
  delete safeRequest.requestHeaders
  delete safeRequest.responseHeaders
  delete safeRequest.requestBody
  delete safeRequest.responseBody

  if (typeof safeRequest.name === 'string') {
    let isCurrentPage = false
    if (typeof window !== 'undefined' && window.location?.origin) {
      try {
        const parsed = new URL(safeRequest.name, window.location.origin)
        isCurrentPage =
          parsed.origin === window.location.origin &&
          parsed.pathname === window.location.pathname
      } catch {
        isCurrentPage = false
      }
    }
    safeRequest.name = isCurrentPage
      ? currentAnalyticsUrl() || '[redacted]'
      : sanitizeReplayAssetUrl(safeRequest.name)
  }

  return safeRequest
}

function cleanPersistedProps(props) {
  if (!props || typeof props !== 'object') return props

  const next = { ...props }
  for (const key of PERSISTED_KEYS_TO_STRIP) delete next[key]

  if (next.$client_session_props?.props) {
    const routeUrl = currentAnalyticsUrl()
    next.$client_session_props = {
      ...next.$client_session_props,
      props: {
        ...next.$client_session_props.props,
        r: '$direct',
        u: routeUrl || undefined,
      },
    }
  }
  return next
}

function hardenPersistence(ph) {
  for (const store of [ph.persistence, ph.sessionPersistence].filter(Boolean)) {
    for (const key of PERSISTED_KEYS_TO_STRIP) store.unregister?.(key)

    if (store.props?.$client_session_props) {
      store.props.$client_session_props = cleanPersistedProps({
        $client_session_props: store.props.$client_session_props,
      }).$client_session_props
      store.save?.()
    }

    if (!wrappedPersistences.has(store)) {
      if (typeof store.register === 'function') {
        const orig = store.register.bind(store)
        store.register = (props, days) => orig(cleanPersistedProps(props), days)
      }
      if (typeof store.register_once === 'function') {
        const origOnce = store.register_once.bind(store)
        store.register_once = (props, defaultValue, days) =>
          origOnce(cleanPersistedProps(props), defaultValue, days)
      }
      wrappedPersistences.add(store)
    }
  }
}

function readMetaContent(name) {
  return document.querySelector(`meta[name="${name}"]`)?.content ?? null
}

function readConfig() {
  const raw = readMetaContent('posthog-config')
  if (!raw) return null
  try {
    return JSON.parse(raw)
  } catch {
    return null
  }
}

function stripCompletedActionFromMeta() {
  const meta = document.querySelector('meta[name="posthog-config"]')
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

function stripTrackingMeta() {
  document.querySelector('meta[name="posthog-config"]')?.remove()
  const stateMeta = document.querySelector('meta[name="posthog-state"]')
  if (stateMeta) stateMeta.content = 'off'
}

function teardownPosthog({
  markRevoked = false,
  broadcastState = null,
  stripMeta = false,
} = {}) {
  const wasTracking = initialized || activeStateToken !== null
  const prevShared = storageGet(window.localStorage, STATE_STORAGE_KEY)

  if (markRevoked) {
    storageSet(window.sessionStorage, REVOKED_STORAGE_KEY, '1')
    revokedUntilFreshResponse = true
  }
  if (stripMeta) stripTrackingMeta()
  if (broadcastState) broadcastStateToken(broadcastState)
  if (wasTracking || (prevShared !== null && prevShared !== 'off')) {
    window.Turbo?.cache?.clear?.()
  }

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

function captureAdminAction(routeContext, via, extra = {}) {
  if (!routeContext?.controller || !routeContext?.action) return

  posthog.capture('admin_action', {
    controller: routeContext.controller,
    action: routeContext.action,
    method: routeContext.method,
    route: routeContext.route,
    viewer_role: routeContext.viewer_role,
    via,
    org_id: routeContext.org_id ?? null,
    ...extra,
  })
}

function handleTurboBeforeRender() {
  const nextState = readMetaContent('posthog-state')
  const nextConfig = readConfig()

  if (
    !nextConfig ||
    (activeStateToken !== null && nextState !== activeStateToken)
  ) {
    teardownPosthog({
      markRevoked: true,
      stripMeta: !nextConfig,
    })
  }
}

function handlePageShow(event) {
  if (!event.persisted) return

  const sharedState = storageGet(window.localStorage, STATE_STORAGE_KEY)
  const pageState = readMetaContent('posthog-state')
  if (
    storageGet(window.sessionStorage, REVOKED_STORAGE_KEY) === '1' ||
    sharedState === 'off' ||
    (sharedState && pageState && sharedState !== pageState)
  ) {
    teardownPosthog({ markRevoked: true, stripMeta: true })
  }
}

function handleStorageEvent(event) {
  if (event.key !== STATE_STORAGE_KEY || activeStateToken === 'anon') return

  const nextState = event.newValue
  if (
    nextState === 'off' ||
    (activeStateToken !== null && nextState && nextState !== activeStateToken)
  ) {
    teardownPosthog({ markRevoked: true, stripMeta: true })
  }
}

function handleTurboFetchResponse(event) {
  const fetchResponse = event.detail?.fetchResponse
  if (!fetchResponse) return

  const isPrefetch =
    fetchResponse.response?.headers?.get('X-HCB-Prefetch') === '1'
  if (event.target?.tagName === 'A' && isPrefetch) return

  const serverState = fetchResponse.response?.headers?.get(
    'X-HCB-PostHog-State'
  )
  if (serverState) {
    const sharedState = storageGet(window.localStorage, STATE_STORAGE_KEY)
    const stalePrefetch =
      isPrefetch &&
      (revokedUntilFreshResponse ||
        sharedState === 'off' ||
        (sharedState && serverState !== sharedState))

    if (
      stalePrefetch ||
      serverState === 'off' ||
      (activeStateToken !== null && serverState !== activeStateToken)
    ) {
      teardownPosthog({
        markRevoked: true,
        broadcastState: stalePrefetch ? null : serverState,
        stripMeta: true,
      })
      return
    }
    if (!isPrefetch && event.target?.tagName !== 'TURBO-FRAME') {
      revokedUntilFreshResponse = false
    }
  }

  if (!initialized || posthog.has_opted_out_capturing()) return

  const target = event.target
  const extra = {}
  let via = null
  if (target?.tagName === 'TURBO-FRAME') {
    via = 'turbo_frame'
    if (target.id) extra.turbo_frame = target.id
  } else if (target?.tagName === 'FORM' && !fetchResponse.redirected) {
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
  const stateToken = readMetaContent('posthog-state')

  if (!config || revokedUntilFreshResponse) {
    // Only broadcast 'off' on a fresh opted-out page — never re-broadcast stale
    // identity metadata from a previously revoked tab.
    teardownPosthog({
      markRevoked: true,
      broadcastState: !revokedUntilFreshResponse && !config ? 'off' : null,
      stripMeta: revokedUntilFreshResponse,
    })
    return
  }

  storageSet(window.sessionStorage, REVOKED_STORAGE_KEY, null)
  broadcastStateToken(stateToken)
  if (currentPageContext?.route) {
    previousAnalyticsPathname = currentPageContext.route
  }
  currentPageContext = config.page ?? null
  activeStateToken = stateToken

  if (!initialized) {
    posthog.init(config.apiKey, {
      api_host: `${window.location.origin}${config.apiHost}`,
      ui_host: config.uiHost,
      cross_subdomain_cookie: false,
      person_profiles: 'identified_only',
      capture_pageview: false,
      capture_pageleave: true,
      capture_performance: false,
      capture_heatmaps: false,
      capture_dead_clicks: false,
      capture_exceptions: false,
      enable_recording_console_log: false,
      rageclick: false,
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
      property_denylist: Array.from(STRIPPED_EXACT_PROPERTIES),
      before_send: sanitizeEvent,
      loaded: hardenPersistence,
      session_recording: {
        inlineStylesheet: false,
        maskAllInputs: true,
        maskTextClass: 'ph-mask',
        maskTextSelector: 'title',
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

  const wasIdentified =
    identifiedUserId !== null || Boolean(posthog._isIdentified?.())
  if (
    wasIdentified &&
    (!config.user?.id || posthog.get_distinct_id() !== config.user.id)
  ) {
    posthog.reset()
    identifiedUserId = null
  }

  hardenPersistence(posthog)

  const pageProps = pagePropertiesFromContext(config.page)
  if (config.page) {
    posthog.register(pageProps)
    if (!config.page.org_id) posthog.unregister('org_id')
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

  const isStaff = Boolean(config.user?.admin || config.user?.auditor)
  if (isStaff && config.completedAction) {
    const actionId = config.completedAction.id
    if (!actionId || !consumedCompletedActionIds.has(actionId)) {
      if (actionId) consumedCompletedActionIds.add(actionId)
      captureAdminAction(config.completedAction, 'form')
    }
    stripCompletedActionFromMeta()
  }

  if (isStaff && config.page) captureAdminAction(config.page, 'page')

  posthog.capture('$pageview', {
    ...(currentAnalyticsUrl() ? { $current_url: currentAnalyticsUrl() } : {}),
    ...(currentAnalyticsPathname()
      ? { $pathname: currentAnalyticsPathname() }
      : {}),
    ...pageProps,
  })
}

export function startPosthog() {
  document.addEventListener('turbo:before-render', handleTurboBeforeRender)
  document.addEventListener('turbo:before-cache', stripCompletedActionFromMeta)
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
