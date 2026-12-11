// First, so its popstate listener runs before Turbo's
import './popover_history'
import $ from 'jquery'
import ReactRailsUJS from 'react_ujs'

// Explicitly import home components to ensure they're in the bundle
// This prevents race conditions when loading via turbo frames
import './components/home'

// Support component names relative to this directory (Wrapped is split into its own entry):
var componentRequireContext = require.context(
  './components',
  true,
  /^(?!\.\/holiday\/Wrapped(\.js)?$)/
)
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
LocalTime.start()

import '@github/text-expander-element'
import 'emoji-picker-element'
