// Save the reviewed project in this tab until email verification completes.
const reviewForm = document.getElementById('review-project')

reviewForm.addEventListener('submit', event => {
  event.preventDefault()
  const fields = new URLSearchParams()
  for (const [name, value] of new FormData(reviewForm)) {
    const match = name.match(/^application_prefill\[(\w+)\]$/)
    if (match && value.trim()) fields.set(match[1], value)
  }

  try {
    sessionStorage.setItem(
      'hcb-application:' + reviewForm.dataset.resume,
      fields.toString()
    )
    location.replace(reviewForm.dataset.signInUrl)
  } catch {
    document.getElementById('storage-error').hidden = false
  }
})
