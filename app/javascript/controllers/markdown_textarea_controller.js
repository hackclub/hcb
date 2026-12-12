import { Controller } from '@hotwired/stimulus'

export default class extends Controller {
  paste(e) {
    const textarea = e.target
    const { selectionStart, selectionEnd, value } = textarea

    const clipboardData = e.clipboardData || window.clipboardData
    if (!clipboardData) return

    if (this.attachPastedImage(e, clipboardData)) return

    if (selectionStart === selectionEnd) return

    const isLegacyClipboardData = clipboardData === window.clipboardData
    const pastedText = isLegacyClipboardData
      ? clipboardData.getData('URL') || clipboardData.getData('Text')
      : clipboardData.getData('text/uri-list') ||
        clipboardData.getData('text/plain')

    if (!pastedText) return
    let url
    try {
      url = new URL(pastedText.trim())
    } catch {
      return
    }

    if (url.protocol !== 'http:' && url.protocol !== 'https:') return

    e.preventDefault()

    const selectedText = value.slice(selectionStart, selectionEnd)
    const markdownLink = `[${selectedText}](${url.href})`

    textarea.focus()
    textarea.setSelectionRange(selectionStart, selectionEnd)
    document.execCommand('insertText', false, markdownLink)
    textarea.dispatchEvent(new Event('input', { bubbles: true }))
  }

  // A pasted image (a screenshot, or "Copy image" in a browser) becomes the
  // comment's attachment. Clipboards that also carry plain text (a range of
  // cells from a spreadsheet, which comes with a picture of itself) paste as
  // text, as before.
  attachPastedImage(e, clipboardData) {
    const input = this.element.form?.querySelector('input[type="file"]')
    if (!input || input.disabled) return false

    if (clipboardData.getData?.('text/plain')) return false

    const image = [...(clipboardData.files || [])].find(file =>
      file.type.startsWith('image/')
    )
    if (!image) return false

    e.preventDefault()
    // Keep a page-wide receipt paste handler (file-drop's globalPaste) from
    // also uploading it as a receipt
    e.stopPropagation()

    const dataTransfer = new DataTransfer()
    dataTransfer.items.add(image)
    input.files = dataTransfer.files
    input.dispatchEvent(new Event('change', { bubbles: true }))
    return true
  }
}
