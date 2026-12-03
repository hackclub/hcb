import { Turbo } from '@hotwired/turbo-rails'

// When a <turbo-frame> is removed while its response body is still arriving (a page render
// replacing it, say), Turbo aborts the request and reading the body rejects with an
// AbortError. Turbo doesn't await that read, so it surfaces as an unhandled rejection.
const FrameController = Turbo.FrameElement.delegateConstructor
const { loadResponse } = FrameController.prototype

FrameController.prototype.loadResponse = function (...args) {
  return loadResponse.apply(this, args).catch(error => {
    if (error?.name !== 'AbortError') throw error
  })
}
