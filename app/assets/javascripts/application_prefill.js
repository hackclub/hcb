// This page loads no analytics or third-party scripts. Keep only the allowed
// project fields in this tab while HCB signs the applicant in.
function openApplicationPrefill() {
  const form = document.getElementById('application-prefill')
  const query = new URLSearchParams(location.search)
  const resume = query.get('resume')
  // The agent guide uses a fragment. Older links used a query string.
  let fields = location.hash
    ? new URLSearchParams(location.hash.slice(1))
    : query
  history.replaceState(null, '', location.pathname)

  try {
    if (resume) {
      const key = 'hcb-application:' + resume
      fields = new URLSearchParams(sessionStorage.getItem(key) || '')
      sessionStorage.removeItem(key)
      // Only the review form stores new projects. A link alone never saves.
      if (!fields.has('draft') && !form.dataset.signInUrl) {
        form.action = form.dataset.saveUrl
      }
    }

    const project = new URLSearchParams()
    for (const input of form.querySelectorAll('[data-field]')) {
      const field = input.dataset.field
      const value = fields.get(field)
      if (!value?.trim()) continue
      project.set(field, value)
      input.value = value
      input.disabled = false
    }
    const age = project.get('teen_led')
    if (age !== 'false' && !(age === null && project.has('draft'))) return false

    // Existing drafts require the owner to sign in before HCB can load them.
    // New applications can be reviewed anonymously and only ask for sign-in
    // when the applicant chooses to save.
    if (form.dataset.signInUrl && project.has('draft')) {
      sessionStorage.setItem(
        'hcb-application:' + form.dataset.resume,
        project.toString()
      )
      location.replace(form.dataset.signInUrl)
    } else {
      form.requestSubmit()
    }
    return true
  } catch {
    // Storage may be disabled. The original link still works after sign-in.
    return false
  }
}

if (openApplicationPrefill()) {
  document.getElementById('opening').hidden = false
} else {
  document.getElementById('prefill-error').hidden = false
}
