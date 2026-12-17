// First, so its popstate listener runs before Turbo's
import './popover_history'
import $ from 'jquery'
import ReactRailsUJS from 'react_ujs'

// Initialize Intl polyfill globally before any components load
// This prevents "IntlPolyfill is not defined" errors
import 'intl'
import 'intl/locale-data/jsonp/en-US'

// Explicitly import home components to ensure they're in the bundle
// This prevents race conditions when loading via turbo frames
import './components/home'

// Support component names relative to this directory:
var componentRequireContext = require.context('./components', true)
ReactRailsUJS.useContext(componentRequireContext)

ReactRailsUJS.handleEvent('turbo:load', ReactRailsUJS.handleMount)
ReactRailsUJS.handleEvent('turbo:before-render', ReactRailsUJS.handleUnmount)

ReactRailsUJS.handleEvent('turbo:frame-load', ReactRailsUJS.handleMount)
ReactRailsUJS.handleEvent('turbo:frame-render', ReactRailsUJS.handleUnmount)

document.addEventListener('turbo:before-cache', () => {
  $('.field_with_errors').removeClass('field_with_errors')
})

import './controllers'
import './confirm'
import './modal'

import { Turbo } from '@hotwired/turbo-rails'
window.Turbo = Turbo
import './turbo_frame_abort'

// Runs the `data-herb-*` actions and state in our reactive views. It
// follows Turbo visits, frames and streams on its own.
//
// Started here rather than left to start itself on the next microtask: Stimulus
// connects controllers on a microtask too, and a controller calling `useState`
// before the runtime is up gets a state that never reads or writes anything.
// These are the options the automatic start would have used.
import { Runtime } from 'reactionview'
Runtime.start({ state: { debounce: 150 } })

import LocalTime from 'local-time'
// The full date shown when hovering a time (see DateFormatHelper)
LocalTime.config.i18n.en.datetime.formats.default =
  '%A, %B %e, %Y at %l:%M%P %Z'
LocalTime.config.i18n.en.datetime.formats.default_24h =
  '%A, %B %e, %Y at %H:%M %Z'
LocalTime.start()

import '@github/text-expander-element'
import 'emoji-picker-element'
