// The expander's events don't bubble, so listen as they're captured, which also
// covers comment forms added after the page loads.
document.addEventListener('text-expander-change', function(event) {
  const {key, provide, text} = event.detail
  if (key !== '@') return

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
  if (key === '@') {
    event.detail.value = item.getAttribute('data-value')
  }
}, true)

document.addEventListener('text-expander-activate', function(event) {
  event.target.querySelector('.mention-suggestions[popover]')?.showPopover?.()
}, true)
