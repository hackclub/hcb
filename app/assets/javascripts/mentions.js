// With the admin redesign, comment forms mostly open in popovers, which load
// after the page does. The expander's events don't bubble, so listen for them
// as they're captured: that covers forms added later (popovers, lazy frames,
// morphs).
//
// Without the redesign, only expanders on the page at `turbo:load` suggest
// mentions, as before. Once the redesign's flag is gone, drop `mentionsEnabled` and
// the `turbo:load` listener.
const mentionExpanders = new WeakSet()

function mentionsEnabled(expander) {
  return mentionExpanders.has(expander) || document.querySelector('meta[name="admin-redesign"]') !== null
}

document.addEventListener("turbo:load", function() {
  document.querySelectorAll('text-expander').forEach((expander) => mentionExpanders.add(expander))
})

document.addEventListener('text-expander-change', function(event) {
  const {key, provide, text} = event.detail
  if (key !== '@' || !mentionsEnabled(event.target)) return

  // This form's own list: a popover's form sits over the page's.
  const source = event.target.closest('form')?.querySelector('.mention-suggestions') || document.querySelector('.mention-suggestions')
  if (!source) return

  const suggestions = source.cloneNode(true)
  suggestions.hidden = false
  let count = 0
  for (const suggestion of suggestions.children) {
    if (!suggestion.dataset.search.toLowerCase().includes(text.toLowerCase())) {
      suggestion.classList.add("display-none")
    } else {
      suggestion.classList.remove("display-none")
      count++
    }
  }
  provide(Promise.resolve({matched: count > 0, fragment: suggestions}))
}, true)

document.addEventListener('text-expander-value', function(event) {
  const {key, item} = event.detail
  if (key === '@' && mentionsEnabled(event.target)) {
    event.detail.value = item.getAttribute('data-value')
  }
}, true)

document.addEventListener('text-expander-activate', function(event) {
  if (!mentionsEnabled(event.target)) return

  event.target.querySelector('.mention-suggestions[popover]')?.showPopover?.()
}, true)
