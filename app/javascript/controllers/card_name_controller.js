import { Controller } from '@hotwired/stimulus'
import { automatic, normalize, problem } from '../common/card_name'

// Previews the name that'll be printed on someone's cards while they edit the
// names it comes from. See app/views/users/_card_name_field.html.erb.
export default class extends Controller {
  static targets = [
    'fullName',
    'preferredName',
    'cardName',
    'preview',
    'name',
    'problem',
    'edit',
    'editor',
  ]
  static values = { problems: Object }

  // The browser may have restored what was typed before a reload or a "back".
  connect() {
    this.update()
  }

  update() {
    // The name is final once a card has been issued.
    if (!this.hasCardNameTarget) return

    const automaticName = automatic({
      preferredName: this.preferredNameTarget.value,
      fullName: this.fullNameTarget.value,
    })
    const name = normalize(this.cardNameTarget.value) || automaticName
    const reason = problem(name)

    this.cardNameTarget.placeholder = automaticName
    this.nameTarget.textContent = name
    this.previewTarget.hidden = reason !== null
    this.problemTarget.hidden = reason === null
    this.problemTarget.textContent = reason ? this.problemsValue[reason] : ''
    this.problemTarget.classList.toggle('primary', reason !== 'blank')
  }

  edit() {
    this.editorTarget.hidden = !this.editorTarget.hidden
    this.editTarget.setAttribute('aria-expanded', !this.editorTarget.hidden)
    if (!this.editorTarget.hidden) this.cardNameTarget.focus()
  }
}
