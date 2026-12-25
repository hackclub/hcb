// First, so its popstate listener runs before Turbo's
import './popover_history'
import $ from 'jquery'
import ReactRailsUJS from 'react_ujs'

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
import { startPosthog } from './posthog'

startPosthog()

import { Turbo } from '@hotwired/turbo-rails'
window.Turbo = Turbo
import './turbo_frame_abort'

// A turbo-frame removed while its response is still arriving (a popover closing
// or loading something else, or the page changing under it) cancels its
// request, which makes reading the rest of the response fail. Turbo reads it
// without catching that, so it would surface as an uncaught error. The frame
// is gone, so there's nothing to render: it reads as empty instead. That goes
// for any aborted read of a frame's response, which never renders either way.
document.addEventListener(
  'turbo:before-fetch-response',
  ({ target, detail: { fetchResponse } }) => {
    if (target.localName !== 'turbo-frame') return

    // Turbo's own getter, which a later Turbo might rename or move
    const read = Object.getOwnPropertyDescriptor(
      Object.getPrototypeOf(fetchResponse),
      'responseHTML'
    )?.get
    if (!read) return

    Object.defineProperty(fetchResponse, 'responseHTML', {
      configurable: true,
      get: () =>
        read.call(fetchResponse).catch(error => {
          if (error.name !== 'AbortError') throw error
        }),
    })
  }
)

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
