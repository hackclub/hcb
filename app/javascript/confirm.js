import swal from './common/swal'
import { Turbo } from '@hotwired/turbo-rails'

function showConfirm(
  message,
  { title = 'Are you sure?', confirmText = 'Confirm', dangerMode = false } = {}
) {
  return swal({
    title,
    text: message === title ? '' : message,
    buttons: ['Cancel', confirmText],
    dangerMode,
  }).then(v => !!v)
}

function reenableFormElements(formElement) {
  const jQuery = window.jQuery
  if (formElement && jQuery?.rails)
    jQuery.rails.enableFormElements(jQuery(formElement))
}

Turbo.config.forms.confirm = (message, formElement, submitter) => {
  const dangerMode = Boolean(
    submitter?.hasAttribute('data-turbo-confirm-danger') ||
    formElement?.hasAttribute('data-turbo-confirm-danger')
  )
  return showConfirm(message, { dangerMode }).then(confirmed => {
    if (!confirmed) reenableFormElements(formElement)
    return confirmed
  })
}
window.showConfirm = showConfirm
window.swal = swal

export default showConfirm
