import { Controller } from '@hotwired/stimulus'

export default class extends Controller {
  static targets = [
    'display',
    'form',
    'input',
    'tooltip',
    'yield',
    'memoDisplay',
    'sawSuggestion',
  ]

  connect() {
    // Some usages (e.g. the ledger-item heading) don't have a live tooltip
    // target until a memo actually exists, so don't assume it's there.
    if (!this.hasTooltipTarget) return

    this.tooltipObserver = new MutationObserver(() =>
      this.syncInputFromDisplay()
    )
    this.tooltipObserver.observe(this.tooltipTarget, { childList: true })
  }

  disconnect() {
    this.tooltipObserver?.disconnect()
  }

  syncInputFromDisplay() {
    const memo = this.tooltipTarget.textContent.trim()
    this.inputTarget.value = memo
    this.inputTarget.defaultValue = memo
    this.tooltipTarget.title = memo

    // The heading yields the linked object's own description until the item
    // has a custom memo, so a rename swaps in the memo and clearing it swaps
    // the description back. The streamed memo text says which state we're in.
    if (this.hasYieldTarget) {
      const custom =
        this.tooltipTarget.querySelector('[data-custom-memo="true"]') !== null
      this.yieldTarget.hidden = custom
      this.memoDisplayTarget.hidden = !custom
    }
  }

  editOnShiftClick(e) {
    if (!e.shiftKey) return

    e.preventDefault()
    e.stopImmediatePropagation()

    this.edit()
  }

  edit(e) {
    e?.preventDefault()

    if (this.hasSawSuggestionTarget) this.sawSuggestionTarget.value = 'false'
    this.displayTarget.hidden = true
    this.formTarget.hidden = false
    this.inputTarget.focus()
    this.inputTarget.select()
  }

  // The AI memo icon hands us a suggestion to rename with, in place of the
  // edit page the HCB code heading navigated to.
  editWithSuggestion(e) {
    this.edit(e)

    if (this.hasSawSuggestionTarget) this.sawSuggestionTarget.value = 'true'
    this.inputTarget.value = e.params.suggestion
    this.inputTarget.select()
  }

  cancel() {
    this.inputTarget.value = this.inputTarget.defaultValue
    this.showDisplay()
  }

  keydown(e) {
    if (e.key !== 'Escape') return

    // Claimed, so it doesn't also close what's open around it (app/javascript/layers.js)
    e.preventDefault()
    this.cancel()
  }

  save() {
    // Hiding the still-focused input (showDisplay, after Enter or Escape) blurs
    // it, but on the browser's next frame rather than right away. By then the
    // rename has been sent or cancelled, so don't send it (again).
    if (this.formTarget.hidden) return

    this.formTarget.requestSubmit()
  }

  submitEnd(e) {
    if (!e.detail.success) return

    this.showDisplay()
    this.flashRenamed()
  }

  showDisplay() {
    this.formTarget.hidden = true
    this.displayTarget.hidden = false
  }

  flashRenamed() {
    this.displayTarget.classList.remove('renamed')
    void this.displayTarget.offsetWidth // restart the CSS animation
    this.displayTarget.classList.add('renamed')
  }
}
