import { Controller } from '@hotwired/stimulus'

// Warns, without blocking, when the name or email typed into a contact form
// already belongs to another of the organization's contacts. Each contact is
// also a Stripe customer, so a duplicate splits the sponsor's invoice history
// in two; but the organizer may really mean a different contact, so this only
// points at the existing one.
export default class extends Controller {
  static targets = ['id', 'name', 'email', 'warning', 'message', 'link']
  static values = { contacts: Array }

  connect() {
    this.check()
  }

  check() {
    // The invoice form fills these fields from the selected existing contact,
    // which must not be reported as a duplicate of itself.
    const id = this.hasIdTarget ? this.idTarget.value : ''
    const others = this.contactsValue.filter(
      contact => String(contact.id) !== id
    )

    const name = normalizeName(this.nameTarget.value)
    const email = normalizeEmail(this.emailTarget.value)
    const byName =
      name && others.find(contact => normalizeName(contact.name) === name)
    const byEmail =
      email &&
      others.find(contact => normalizeEmail(contact.contact_email) === email)

    const match = byEmail || byName
    this.warningTarget.hidden = !match
    if (!match) return

    this.messageTarget.textContent = describe(byName, byEmail)
    this.linkTarget.href = match.url
  }
}

function describe(byName, byEmail) {
  if (byName && byName === byEmail) {
    return `${byName.name} (${byName.contact_email}) is already a contact.`
  }
  if (byName && byEmail) {
    return `There's already a contact named ${byName.name}, and this email already belongs to ${byEmail.name}.`
  }
  if (byName) {
    return `There's already a contact named ${byName.name} (${byName.contact_email}).`
  }
  return `This email already belongs to ${byEmail.name}.`
}

function normalizeName(name) {
  return name.trim().replace(/\s+/g, ' ').toLowerCase()
}

// Matches Sponsor's `normalizes :contact_email`
function normalizeEmail(email) {
  return email.trim().toLowerCase()
}
