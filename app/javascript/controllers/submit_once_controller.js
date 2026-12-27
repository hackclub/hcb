import { Controller } from '@hotwired/stimulus'

// Sends a form once, until the page shows the result.
//
// Turbo doesn't stop a form being sent twice. It disables the button that
// was clicked, but only until the response arrives, which is before the page
// renders it, and Cmd+Enter (ui.js) submits with no button to disable. A
// second submit aborts the first request in the browser, but by then the
// server has saved it, so the comment is posted twice.
export default class extends Controller {
  connect() {
    this.element.addEventListener('submit', this.submit)
    this.element.addEventListener('turbo:submit-start', this.start)
    this.element.addEventListener('turbo:submit-end', this.end)
    document.addEventListener('turbo:render', this.reset)
    document.addEventListener('turbo:frame-render', this.reset)
  }

  disconnect() {
    this.element.removeEventListener('submit', this.submit)
    this.element.removeEventListener('turbo:submit-start', this.start)
    this.element.removeEventListener('turbo:submit-end', this.end)
    document.removeEventListener('turbo:render', this.reset)
    document.removeEventListener('turbo:frame-render', this.reset)
  }

  // Runs on the form, before Turbo's listener on the document or frame
  submit = event => {
    if (this.sending) event.preventDefault()
  }

  start = () => {
    this.sending = true
  }

  // A failed post can be sent again. A successful one waits for the render
  // that follows: it replaces the form, or morphs it in place on a page
  // refresh, which keeps this controller and its state.
  end = event => {
    if (!event.detail.success) this.sending = false
  }

  reset = () => {
    this.sending = false
  }
}
