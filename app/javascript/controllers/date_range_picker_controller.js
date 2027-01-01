import { Controller } from '@hotwired/stimulus'
import { openFloating } from '../floating'

export default class extends Controller {
  static values = {
    initialStart: String,
    initialEnd: String,
    placeholderStart: { type: String, default: 'YYYY-MM-DD' },
    placeholderEnd: { type: String, default: 'YYYY-MM-DD' },
    nameStart: String,
    nameEnd: String,
    // The id of an element inside the filter form this picker belongs to. The
    // menu clones the picker out of the form, so it can't find the form itself.
    formAnchor: String,
    idStart: String,
    idEnd: String,
    min: String,
    max: String,
    // A later limit for the start only, like a contract that can't start too far out
    startMax: String,
    // The end has to come after the start (no one-day ranges)
    endAfterStart: Boolean,
    // How long a range can be, like a contract of up to a year (12)
    maxLengthMonths: Number,
    required: Boolean,
    disabled: Boolean,
    // "inline" renders the calendar in place (inside a menu, say);
    // "popover" shows it under the inputs on focus.
    mode: { type: String, default: 'inline' },
    // Inline only: the picker's own Filter button, which navigates with the
    // range. Turn it off when a form submits the fields (see #keepsTyped).
    filterButton: { type: Boolean, default: true },
    // Picks one day instead of a range, with no fields of its own (another
    // field shows the date, like the segmented date of birth)
    single: Boolean,
  }

  connect() {
    this.form = this.element.closest('form')
    this.form?.addEventListener('reset', this.#reset)
    // Moved, not redrawn (a modal is moved to <body> as it opens, and back as
    // it closes): the dates are left as they were, like the form's other fields
    if (this.$typedStart && this.element.contains(this.$typedStart)) return

    this.min = this.#clampDay(this.#parseDate(this.minValue))
    this.max = this.#clampDay(this.#parseDate(this.maxValue))
    this.startMax = this.#clampDay(this.#parseDate(this.startMaxValue))
    this.hovered = null
    this.calendarId = `date-range-picker-${Math.random().toString(36).slice(2)}`
    this.#loadInitialRange()
    this.#render()
  }

  disconnect() {
    // Leaving the page: nothing to announce, and no field to go back to
    this.disconnecting = true
    this.#closePopover({ animate: false })
    this.disconnecting = false
    this.form?.removeEventListener('reset', this.#reset)
  }

  #loadInitialRange() {
    this.start = this.#clampDay(this.#parseDate(this.initialStartValue))
    this.end = this.#clampDay(this.#parseDate(this.initialEndValue))
    this.picking = null
    // Opens on a month with days you can pick
    this.view = this.#clampToBounds(this.start || this.end || new Date())
    this.typedStart = this.#formatDate(this.start)
    this.typedEnd = this.#formatDate(this.end)
    this.emittedRange = this.#rangeKey()
  }

  // form.reset() puts the inputs back as the page drew them; the calendar follows.
  // The range goes first, so closing the calendar has no change to announce.
  #reset = () => {
    this.#loadInitialRange()
    this.#closePopover({ animate: false })
    // The reset event comes before the inputs are reset
    setTimeout(() => {
      this.#syncInputs()
      this.#renderCalendar()
    })
  }

  get #isPopover() {
    return this.modeValue === 'popover'
  }

  // With its own Filter button, the picker drops a typed date it can't use.
  // Otherwise a form submits the fields (Enter does so without a blur), so the
  // date is kept, to be fixed, with a message that blocks submitting it.
  get #keepsTyped() {
    return this.#isPopover || !this.filterButtonValue
  }

  get #isOpen() {
    return Boolean(this.closeFloating)
  }

  // Opened from a field (`which`), a click sets that field's date, even if
  // the last pick moved on to the end without focus leaving the start field
  #openPopover(which) {
    if (!this.#isPopover || this.#isOpen || this.suppressOpen) return

    if (which) this.#pickFrom(which)
    this.closeFloating = openFloating({
      owner: this,
      anchor: this.$inputs,
      content: this.$calendar,
      inside: [this.element],
      placement: 'bottom-end',
      onClose: () => this.#popoverClosed(),
    })
    this.#setExpanded(true)
    // The calendar covers the spot under the field
    this.$calendar.prepend(this.$error)
  }

  // From a field, by focus or a click. Opening shows that field's month (the
  // end's can be a year from the start's); once open, the month paged to stays.
  #openFrom(which) {
    const opening = !this.#isOpen && !this.suppressOpen
    this.#pickFrom(which)
    if (opening) this.#showMonthOf(which)
    this.#openPopover()
  }

  #showMonthOf(which) {
    const day =
      which === 'end' ? this.end || this.start : this.start || this.end
    if (!day) return
    const view = this.#clampToBounds(day)
    const changed =
      view.getMonth() !== this.view.getMonth() ||
      view.getFullYear() !== this.view.getFullYear()
    this.view = view
    if (changed) this.#renderCalendar()
  }

  // A click sets the date of the field you're in
  #pickFrom(which) {
    this.lastInput = which === 'end' ? this.$typedEnd : this.$typedStart
    this.picking = which === 'end' && this.start ? 'end' : 'start'
    this.#paintHover()
  }

  #closePopover(options) {
    this.closeFloating?.(options)
  }

  #popoverClosed() {
    this.closeFloating = null
    this.hovered = null
    this.#setExpanded(false)
    this.$inputs.after(this.$error)
    if (this.disconnecting) return
    // Changes made while it was open are announced now, all at once
    this.#emitChange()
    // Closed with Escape from inside the calendar: back to the field, not <body>
    if (this.$calendar.contains(document.activeElement))
      this.#focusWithoutOpening(this.lastInput || this.$typedStart)
  }

  #setExpanded(expanded) {
    this.$typedStart.setAttribute('aria-expanded', expanded)
    this.$typedEnd.setAttribute('aria-expanded', expanded)
  }

  #focusWithoutOpening(input) {
    this.suppressOpen = true
    input.focus()
    this.suppressOpen = false
  }

  // Tabbing (or otherwise moving focus) away closes it. A click on a day can
  // blur the field with nothing to focus next; outside clicks handle those.
  #closeIfFocusLeft = event => {
    const next = event.relatedTarget
    if (next && !this.element.contains(next) && !this.$calendar.contains(next))
      this.#closePopover()
  }

  #isOutOfBounds(day) {
    return (
      (this.min && this.#isBefore(day, this.min)) ||
      (this.max && this.#isBefore(this.max, day))
    )
  }

  #isAfterStartMax(day) {
    return Boolean(this.startMax) && this.#isBefore(this.startMax, day)
  }

  // The latest end that works with the start (see maxLengthMonths)
  get #latestEnd() {
    if (!this.start || !this.maxLengthMonthsValue) return null
    return this.#addMonthsToDay(this.start, this.maxLengthMonthsValue)
  }

  // Why `day` can't be the end, if it can't (with the start as it is)
  #endProblem(day) {
    if (!this.start) return null
    if (this.endAfterStartValue && !this.#isBefore(this.start, day))
      return 'Pick an end date after the start date.'
    // Typed dates that are kept can be out of order (see #commitTyped)
    if (this.#isBefore(day, this.start))
      return `Pick an end date on or after ${this.#formatDate(this.start)}.`
    if (this.#latestEnd && this.#isBefore(this.#latestEnd, day))
      return `Pick an end date on or before ${this.#formatDate(this.#latestEnd)}.`
    return null
  }

  // Whether the next click sets the start. Filter menus take turns: a click
  // starts a range and the next one ends it. Forms follow the field you're
  // in, so you can change just the end.
  get #picksStart() {
    if (!this.start) return true
    if (this.#isPopover && this.picking) return this.picking === 'start'
    return Boolean(this.end)
  }

  // What a click on `day` sets: when ending a range, an earlier day starts it
  #roleOf(day) {
    return this.#picksStart || this.#isBefore(day, this.start) ? 'start' : 'end'
  }

  // Days a click can't use right now
  #isUnpickable(day) {
    if (this.#isOutOfBounds(day)) return true
    if (this.#roleOf(day) === 'start') return this.#isAfterStartMax(day)
    return Boolean(this.#endProblem(day))
  }

  #clampToBounds(date) {
    const day = this.#clampDay(date)
    if (this.min && this.#isBefore(day, this.min)) return this.min
    if (this.max && this.#isBefore(this.max, day)) return this.max
    return day
  }

  // When typed dates are kept (see #keepsTyped), one that can't be used stays
  // put with a message on submit, rather than quietly disappearing
  #validate(input) {
    if (!this.#keepsTyped) return

    let message = ''
    if (input.value) {
      const day = this.#clampDay(this.#parseDate(input.value))
      if (!day) message = 'Enter a date as YYYY-MM-DD.'
      else if (this.min && this.#isBefore(day, this.min))
        message = `Pick a date on or after ${this.#formatDate(this.min)}.`
      else if (this.max && this.#isBefore(this.max, day))
        message = `Pick a date on or before ${this.#formatDate(this.max)}.`
      else if (input === this.$typedStart && this.#isAfterStartMax(day))
        message = `Pick a start date on or before ${this.#formatDate(this.startMax)}.`
      else if (input === this.$typedEnd) message = this.#endProblem(day) || ''
    }
    input.setCustomValidity(message)
  }

  #validateBoth() {
    this.#validate(this.$typedStart)
    this.#validate(this.$typedEnd)
  }

  // Shows which kept dates can't be used, ahead of the browser's message on
  // submit. For dates that are done being typed (see the input listener).
  #markInvalid() {
    this.#validateBoth()
    if (!this.#keepsTyped) return

    for (const input of [this.$typedStart, this.$typedEnd]) {
      // Not the browser's own messages, like a required field's
      const message = input.validity.customError ? input.validationMessage : ''
      input.setAttribute('aria-invalid', Boolean(message))
    }
    this.#showError()
  }

  // The reason, under the fields (in the calendar while it's open) and read
  // out with them: the first one, when both dates are marked
  #showError() {
    let shown = ''
    for (const input of [this.$typedStart, this.$typedEnd]) {
      const marked = input.getAttribute('aria-invalid') === 'true'
      if (marked && !shown) shown = input.validationMessage
      const describedBy = [
        this.#isPopover && `${this.calendarId}-hint`,
        marked && `${this.calendarId}-error`,
      ].filter(Boolean)
      if (describedBy.length)
        input.setAttribute('aria-describedby', describedBy.join(' '))
      else input.removeAttribute('aria-describedby')
    }
    this.$error.textContent = shown
    this.$error.hidden = !shown
  }

  #syncInputs() {
    this.$typedStart.value = this.typedStart = this.#formatDate(this.start)
    this.$typedEnd.value = this.typedEnd = this.#formatDate(this.end)
    this.#markInvalid()
  }

  // The closest day a click can use, later ones first: an end comes after
  // the start
  #nearestPickable(day) {
    for (const direction of [1, -1]) {
      for (let days = 1; days <= 62; days++) {
        const candidate = this.#shiftDay(day, direction * days)
        if (!this.#isUnpickable(candidate)) return candidate
      }
    }
    return null
  }

  #focusDay(day) {
    if (this.#isUnpickable(day)) day = this.#nearestPickable(day) || day
    if (
      day.getMonth() !== this.view.getMonth() ||
      day.getFullYear() !== this.view.getFullYear()
    ) {
      this.view = day
      this.#renderCalendar()
    }
    const button =
      this.$dayButtons.find(
        button => this.#isSameDay(button.__day, day) && !button.disabled
      ) ||
      // That day can't be picked (say, a typed date past a limit): the
      // first one in its month that can
      this.$dayButtons.find(
        button =>
          !button.disabled && button.__day.getMonth() === this.view.getMonth()
      )
    // Not scrolled to: just opened, the calendar isn't in its place yet (see
    // openFloating), and the page would jump to where it is
    button?.focus({ preventScroll: this.#isPopover })
  }

  #startOfMonth(date) {
    const result = new Date(date)
    result.setDate(1)
    result.setHours(0, 0, 0, 0)
    return result
  }

  // For paging: from the 1st, so Jan 31 + 1 is February, not March 3
  #addMonths(date, monthsToAdd) {
    const result = this.#startOfMonth(date)
    result.setMonth(result.getMonth() + monthsToAdd)
    return result
  }

  // The same day n months later, or the month's last day if it has no such
  // day, like Ruby's `date + n.months` (Feb 29 + 12 months is Feb 28)
  #addMonthsToDay(date, monthsToAdd) {
    const result = this.#addMonths(date, monthsToAdd)
    const lastDay = new Date(
      result.getFullYear(),
      result.getMonth() + 1,
      0
    ).getDate()
    result.setDate(Math.min(date.getDate(), lastDay))
    return result
  }
  #isSameDay(dateA, dateB) {
    return (
      dateA &&
      dateB &&
      dateA.getFullYear() === dateB.getFullYear() &&
      dateA.getMonth() === dateB.getMonth() &&
      dateA.getDate() === dateB.getDate()
    )
  }
  #isBefore(dateA, dateB) {
    return (
      dateA &&
      dateB &&
      new Date(dateA).setHours(0, 0, 0, 0) <
        new Date(dateB).setHours(0, 0, 0, 0)
    )
  }
  #clampDay(date) {
    if (!date) return null
    const result = new Date(date)
    result.setHours(0, 0, 0, 0)
    return result
  }
  #formatDate(date) {
    if (!date) return ''
    const year = date.getFullYear()
    const month = String(date.getMonth() + 1).padStart(2, '0')
    const day = String(date.getDate()).padStart(2, '0')
    return `${year}-${month}-${day}`
  }
  #parseDate(dateString) {
    if (!dateString) return null
    const trimmed = String(dateString).trim()

    // Years from 1000: `new Date(99, …)` is 1999
    let match = trimmed.match(/^([1-9]\d{3})-(\d{1,2})-(\d{1,2})$/)
    if (match) {
      const [, year, monthStr, dayStr] = match
      const month = +monthStr - 1
      const day = +dayStr
      const parsedDate = new Date(+year, month, day)
      return parsedDate.getMonth() === month && parsedDate.getDate() === day
        ? parsedDate
        : null
    }

    match = trimmed.match(/^(\d{1,2})\/(\d{1,2})\/([1-9]\d{3})$/)
    if (match) {
      const [, monthStr, dayStr, year] = match
      const month = +monthStr - 1
      const day = +dayStr
      const parsedDate = new Date(+year, month, day)
      return parsedDate.getMonth() === month && parsedDate.getDate() === day
        ? parsedDate
        : null
    }

    return null
  }

  #monthMatrix(viewDate) {
    const monthStart = this.#startOfMonth(viewDate)
    const firstDayOfCalendar = new Date(monthStart)
    const dayOfWeek = firstDayOfCalendar.getDay()
    firstDayOfCalendar.setDate(firstDayOfCalendar.getDate() - dayOfWeek)
    const weeks = []
    let currentDay = new Date(firstDayOfCalendar)
    for (let weekIndex = 0; weekIndex < 6; weekIndex++) {
      const week = []
      for (let dayIndex = 0; dayIndex < 7; dayIndex++) {
        week.push(new Date(currentDay))
        currentDay.setDate(currentDay.getDate() + 1)
      }
      weeks.push(week)
    }
    return { weeks, start: monthStart }
  }

  #formatInputDate(inputValue) {
    let value = inputValue.replace(/\D/g, '')
    if (value.length > 8) value = value.slice(0, 8)

    if (value.length > 6) {
      value = value.replace(/(\d{4})(\d{2})(\d{0,2})/, '$1-$2-$3')
    } else if (value.length > 4) {
      value = value.replace(/(\d{4})(\d{0,2})/, '$1-$2')
    }
    return value
  }

  #render() {
    this.element.innerHTML = this.#template()

    this.$typedStart = this.element.querySelector('[data-role="typed-start"]')
    this.$typedEnd = this.element.querySelector('[data-role="typed-end"]')
    this.$prevBtn = this.element.querySelector('[data-role="prev-month"]')
    this.$nextBtn = this.element.querySelector('[data-role="next-month"]')
    this.$monthTitle = this.element.querySelector('[data-role="month-title"]')
    this.$weeksGrid = this.element.querySelector('[data-role="weeks"]')
    this.$calendar = this.element.querySelector('[data-role="calendar"]')
    this.$inputs = this.element.querySelector('[data-role="inputs"]')
    this.$error = this.element.querySelector('[data-role="error"]')

    for (const [which, input] of [
      ['start', this.$typedStart],
      ['end', this.$typedEnd],
    ]) {
      input.addEventListener('input', event => {
        const value = this.#formatInputDate(event.target.value)
        // Only when the dashes changed, so editing mid-date keeps the caret there
        if (input.value !== value) input.value = value
        if (which === 'start') this.typedStart = value
        else this.typedEnd = value
        // A whole date shows up in the calendar as you type it. One that
        // doesn't exist (say, mid-edit from 05-31 to 06-31) waits for blur
        // when it'd be dropped, so the field isn't cleared under the caret.
        const whole = /^\d{4}-\d{2}-\d{2}$/.test(value)
        if (whole && (this.#keepsTyped || this.#parseDate(value)))
          this.#commitTyped(which)
        else {
          this.#validateBoth()
          // Still being typed: nothing to point out yet
          input.removeAttribute('aria-invalid')
          this.#showError()
        }
        this.#openPopover(which)
        // A whole start that can be used is done, like a clicked one: the
        // next click sets the end, rather than replacing what was just typed
        if (
          this.#isPopover &&
          which === 'start' &&
          whole &&
          this.start &&
          !input.validity.customError
        ) {
          this.picking = 'end'
          this.#paintHover()
        }
      })
      input.addEventListener('blur', () => this.#commitTyped(which))

      if (!this.#isPopover) continue

      input.addEventListener('focus', () => this.#openFrom(which))
      // Already focused (say, after Escape or picking a range): focus won't
      // fire again. Picks from this field even while open: after a start is
      // picked, focus stays in the start field but picking moves to the end.
      input.addEventListener('click', () => this.#openFrom(which))
      input.addEventListener('keydown', event => {
        if (event.key !== 'ArrowDown') return
        event.preventDefault()
        // What's typed so far counts, even before the field loses focus
        this.#commitTyped(which)
        this.#pickFrom(which)
        this.#openPopover()
        const selected = which === 'end' ? this.end || this.start : this.start
        this.#focusDay(this.#clampToBounds(selected || this.view))
      })
      // The browser focuses the first invalid field on submit, and its message
      // would sit on top of the calendar
      input.addEventListener('invalid', () => {
        this.#closePopover({ animate: false })
        this.suppressOpen = true
        setTimeout(() => (this.suppressOpen = false))
      })
    }

    for (const [button, other, months] of [
      [this.$prevBtn, this.$nextBtn, -1],
      [this.$nextBtn, this.$prevBtn, 1],
    ]) {
      button.addEventListener('click', () => {
        const focused = document.activeElement === button
        this.view = this.#addMonths(this.view, months)
        this.#renderCalendar()
        // At the last month it can page to, it's disabled: focus moves on
        // rather than being lost
        if (focused && button.disabled) {
          const next = other.disabled
            ? this.$dayButtons.find(day => day.tabIndex === 0)
            : other
          next?.focus({ preventScroll: true })
        }
      })
    }

    // Arrow keys move between days, across months too
    this.$weeksGrid.addEventListener('keydown', event => {
      const step = { ArrowLeft: -1, ArrowRight: 1, ArrowUp: -7, ArrowDown: 7 }[
        event.key
      ]
      const day = event.target.__day
      if (!step || !day) return
      event.preventDefault()
      const next = this.#shiftDay(day, step)
      if (!this.#isUnpickable(next)) this.#focusDay(next)
    })

    if (this.#isPopover) {
      this.$calendar.remove()
      this.element.addEventListener('focusout', this.#closeIfFocusLeft)
      this.$calendar.addEventListener('focusout', this.#closeIfFocusLeft)
      // Clicking the calendar leaves focus in the field, like a combobox's
      // suggestions. A blur there would redraw the month under the click, and
      // on phones, picking a day would bring the keyboard back up.
      this.$calendar.addEventListener('mousedown', event =>
        event.preventDefault()
      )
    }
    // A saved date can be outside the contract after it changes
    this.#markInvalid()

    this.#renderCalendar()
  }

  #renderCalendar() {
    const monthNames = [
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December',
    ]
    this.$monthTitle.textContent = `${monthNames[this.view.getMonth()]} ${this.view.getFullYear()}`

    // No paging to months with nothing to pick
    const viewMonth = this.#startOfMonth(this.view)
    this.$prevBtn.disabled =
      !!this.min && !this.#isBefore(this.#startOfMonth(this.min), viewMonth)
    this.$nextBtn.disabled =
      !!this.max && !this.#isBefore(viewMonth, this.#startOfMonth(this.max))

    // Keep keyboard focus on its day when the grid is redrawn
    const focusedDay = this.$weeksGrid.contains(document.activeElement)
      ? document.activeElement.__day
      : null

    const { weeks, start: monthStart } = this.#monthMatrix(this.view)
    const allDays = weeks.flat()
    const fragment = document.createDocumentFragment()

    allDays.forEach(day => {
      const isSelectedStart = this.start && this.#isSameDay(day, this.start)
      const isSelectedEnd = this.end && this.#isSameDay(day, this.end)
      const isInRange = this.#inRange(day)
      const isOutsideCurrentMonth = day.getMonth() !== monthStart.getMonth()

      const backgroundClasses = isInRange
        ? 'bg-info text-white'
        : 'bg-transparent'
      const textClasses = isOutsideCurrentMonth
        ? 'text-gray-400 dark:text-gray-600'
        : 'text-gray-800 dark:text-white'

      const button = document.createElement('button')
      button.type = 'button'
      button.setAttribute('aria-label', day.toDateString())
      button.className = `border-0 relative ${backgroundClasses} ${textClasses} disabled:line-through disabled:opacity-40 disabled:cursor-not-allowed h-7 select-none text-sm transition-shadow hover:shadow-sm`
      button.__day = this.#clampDay(day)
      // One tab stop for the grid (see #setTabStop)
      button.tabIndex = -1
      button.addEventListener('focus', () => this.#setTabStop(button))

      button.addEventListener('click', event => {
        event.stopPropagation()
        this.#pickDay(button.__day)
      })

      button.addEventListener('mouseenter', () => {
        if (button.disabled) return
        this.hovered = button.__day
        this.#paintHover()
      })
      button.addEventListener('mouseleave', () => {
        this.hovered = null
        this.#paintHover()
      })

      const span = document.createElement('span')
      span.className = `inline-flex h-full w-full items-center justify-center ${isSelectedStart || isSelectedEnd ? 'font-semibold' : ''}`
      span.textContent = day.getDate()

      button.appendChild(span)
      fragment.appendChild(button)
    })

    this.$weeksGrid.replaceChildren(fragment)
    this.$dayButtons = Array.from(this.$weeksGrid.children)
    if (focusedDay)
      this.$dayButtons
        .find(button => this.#isSameDay(button.__day, focusedDay))
        ?.focus()

    this.#paintHover()
  }

  // The grid has one tab stop, and arrow keys move between days. It's the day
  // with focus, then whichever it was before, as long as that can be picked.
  // Otherwise the range's start (or today) if it's in the month shown, or the
  // first day there that can be picked.
  #setTabStop(focused) {
    const enabled = this.$dayButtons.filter(button => !button.disabled)
    const inView = button =>
      button.__day.getMonth() === this.view.getMonth() &&
      button.__day.getFullYear() === this.view.getFullYear()
    const day = this.start || this.end || new Date()
    const target =
      (focused && !focused.disabled && focused) ||
      enabled.find(button => button.tabIndex === 0) ||
      enabled.find(
        button => inView(button) && this.#isSameDay(button.__day, day)
      ) ||
      enabled.find(inView) ||
      enabled[0]
    for (const button of this.$dayButtons)
      button.tabIndex = button === target ? 0 : -1
  }

  #shiftDay(date, daysToShift) {
    const result = new Date(date)
    result.setDate(result.getDate() + daysToShift)
    return this.#clampDay(result)
  }

  #paintHover() {
    if (!this.$dayButtons) return

    for (const button of this.$dayButtons) {
      const day = button.__day
      const isStart = this.#isSameDay(day, this.start)
      const isEnd = this.#isSameDay(day, this.end)
      // A lone start shows up too, before there's a range
      const isHighlighted = this.#inRange(day) || isStart || isEnd
      // Here, not when drawn: with startMax, it changes between clicks
      button.disabled = this.#isUnpickable(day)
      button.setAttribute('aria-pressed', Boolean(isStart || isEnd))

      button.classList.toggle('bg-info', isHighlighted)
      button.classList.toggle('text-white', isHighlighted)
      button.classList.toggle('bg-transparent', !isHighlighted)

      button.style.borderRadius =
        button.style.borderTopLeftRadius =
        button.style.borderTopRightRadius =
        button.style.borderBottomLeftRadius =
        button.style.borderBottomRightRadius =
          ''

      if (isHighlighted) {
        const columnIndex = day.getDay()
        const hasLeftNeighbor =
          columnIndex > 0 && this.#inRange(this.#shiftDay(day, -1))
        const hasRightNeighbor =
          columnIndex < 6 && this.#inRange(this.#shiftDay(day, 1))
        const hasTopNeighbor = this.#inRange(this.#shiftDay(day, -7))
        const hasBottomNeighbor = this.#inRange(this.#shiftDay(day, 7))

        const radius = '10px'
        const roundTopLeft = !hasLeftNeighbor && !hasTopNeighbor
        const roundTopRight = !hasRightNeighbor && !hasTopNeighbor
        const roundBottomLeft = !hasLeftNeighbor && !hasBottomNeighbor
        const roundBottomRight = !hasRightNeighbor && !hasBottomNeighbor

        if (
          roundTopLeft &&
          roundTopRight &&
          roundBottomLeft &&
          roundBottomRight
        ) {
          button.style.borderRadius = radius
        } else {
          button.style.borderTopLeftRadius = roundTopLeft ? radius : '0px'
          button.style.borderTopRightRadius = roundTopRight ? radius : '0px'
          button.style.borderBottomLeftRadius = roundBottomLeft ? radius : '0px'
          button.style.borderBottomRightRadius = roundBottomRight
            ? radius
            : '0px'
        }
      }

      button.firstElementChild?.classList.toggle(
        'font-semibold',
        isStart || isEnd
      )
    }

    // Which days can be picked may have changed
    this.#setTabStop()
  }

  #pickDay(day) {
    if (this.#isUnpickable(day)) return

    const previousViewMonth = this.view.getMonth()
    const previousViewYear = this.view.getFullYear()
    const role = this.#roleOf(day)
    const hadFocus = this.$weeksGrid.contains(document.activeElement)
    let keptEnd = false

    if (this.singleValue) {
      this.start = day
      this.end = day
    } else if (this.#isPopover) {
      if (role === 'start') {
        // From the start field, an end that still works stays. From the end
        // field, an earlier day starts the range over.
        const keepEnd = this.picking === 'start' && this.end
        this.start = day
        if (
          !keepEnd ||
          this.#isBefore(this.end, day) ||
          this.#endProblem(this.end)
        )
          this.end = null
        keptEnd = Boolean(this.end)
        // On to the end, which a click sets next
        this.picking = 'end'
      } else {
        this.end = day
      }
    } else if (!this.start && this.end && !this.#isBefore(this.end, day)) {
      // Only an end so far (an open-ended filter): this is its start
      this.start = day
    } else if (!this.start || this.end) {
      this.start = day
      this.end = null
      this.view = day
    } else {
      if (this.#isBefore(day, this.start)) {
        this.end = this.start
        this.start = day
      } else {
        this.end = day
      }
    }

    this.#syncInputs()

    const hasMonthChanged =
      this.view.getMonth() !== previousViewMonth ||
      this.view.getFullYear() !== previousViewYear

    if (hasMonthChanged) {
      this.#renderCalendar()
    } else {
      this.#paintHover()
    }

    this.#emitChange()

    // Done once the end is picked, or the start of a range whose end stays
    // (left open, the next click would quietly change that end). If a day had
    // keyboard focus, it goes back to the field (see #popoverClosed).
    if (this.#isPopover && (role === 'end' || keptEnd)) this.#closePopover()
    // The day picked as the start may not work as an end, and is disabled
    // now: keyboard focus moves to one that does
    else if (hadFocus && this.#isUnpickable(day)) this.#focusDay(day)

    if (this.singleValue)
      document.dispatchEvent(new CustomEvent('hcb:close-menus'))
  }

  #inRange(day) {
    if (this.start && this.end) {
      return !this.#isBefore(day, this.start) && !this.#isBefore(this.end, day)
    }
    if (this.start && this.hovered) {
      const rangeStart = this.#isBefore(this.hovered, this.start)
        ? this.hovered
        : this.start
      const rangeEnd = this.#isBefore(this.hovered, this.start)
        ? this.start
        : this.hovered
      return !this.#isBefore(day, rangeStart) && !this.#isBefore(rangeEnd, day)
    }
    return false
  }

  #commitTyped(which) {
    const input = which === 'start' ? this.$typedStart : this.$typedEnd
    const day = this.#clampDay(this.#parseDate(input.value))
    const previous = this[which]

    const keeps = this.#keepsTyped

    // A date that can't be used is dropped, or kept to be fixed and blocked
    // from submitting (see #keepsTyped and #validate)
    if (!day || (!keeps && this.#isOutOfBounds(day))) {
      this[which] = null
      if (!keeps) {
        input.value = ''
        if (which === 'start') this.typedStart = ''
        else this.typedEnd = ''
      }
      this.#markInvalid()
      this.#paintHover()
      // Cleared: a change too
      this.#emitChange()
      return
    }

    // Typed out of order, kept dates both stay as they are, with a message on
    // the end (see #endProblem), whichever was typed last. Dropped ones make
    // way for the date just typed: a start clears the end, and an end becomes
    // the start. (Days clicked out of order have nothing typed to keep, see
    // #pickDay.)
    if (which === 'start') {
      if (!keeps && this.end && this.#isBefore(this.end, day)) {
        this.end = null
        this.$typedEnd.value = this.typedEnd = ''
      }
      this.start = day
    } else {
      if (!keeps && this.start && this.#isBefore(day, this.start)) {
        this.start = day
        this.$typedStart.value = this.typedStart = this.#formatDate(day)
      }
      this.end = day
    }
    this.#markInvalid()

    // The calendar goes to a newly typed date. Leaving a field you didn't
    // change keeps the month you paged to.
    const view = this.#isSameDay(previous, day)
      ? this.view
      : this.#clampToBounds(day)
    const needsRerender =
      this.view.getMonth() !== view.getMonth() ||
      this.view.getFullYear() !== view.getFullYear()

    this.view = view

    if (needsRerender) {
      this.#renderCalendar()
    } else {
      this.#paintHover()
    }

    this.#emitChange()
  }

  submitFilter() {
    const form = this.#anchorForm()

    // Inside a filter form, submit the whole form so the other filters'
    // current (possibly unsaved) values go along with the dates.
    if (form) {
      this.#writeDatesTo(form)
      form.requestSubmit()
      return
    }

    const params = new URLSearchParams()

    if (this.start)
      params.set(this.nameStartValue, this.#formatDate(this.start))
    if (this.end) params.set(this.nameEndValue, this.#formatDate(this.end))

    // Collect other hidden params from the cloned menu content
    const container = this.element.parentElement
    if (container) {
      container.querySelectorAll('input[type="hidden"]').forEach(input => {
        params.set(input.name, input.value)
      })
    }

    const url = new URL(window.location.href)
    url.search = params.toString()
    window.location.href = url.toString()
  }

  // The menu works on a copy of this picker outside the filter form, so the
  // form's own fields would still hold the old dates when its Search button
  // submits. Keep them, and the copy the menu clones next time, in step.
  #syncFormAnchor() {
    const form = this.#anchorForm()
    if (!form || form.contains(this.element)) return
    const start = this.#formatDate(this.start)
    const end = this.#formatDate(this.end)
    this.#writeDatesTo(form)
    form
      .querySelectorAll(
        `[data-date-range-picker-form-anchor-value="${CSS.escape(this.formAnchorValue)}"]`
      )
      .forEach(source => {
        source.setAttribute('data-date-range-picker-initial-start-value', start)
        source.setAttribute('data-date-range-picker-initial-end-value', end)
      })
  }

  // The filter form this picker belongs to, found through its anchor element
  // since the menu's copy of the picker sits outside the form.
  #anchorForm() {
    if (!this.hasFormAnchorValue) return null
    return document.getElementById(this.formAnchorValue)?.closest('form')
  }

  // Writes the current range into every one of the form's start and end
  // fields.
  #writeDatesTo(form) {
    for (const [name, value] of [
      [this.nameStartValue, this.#formatDate(this.start)],
      [this.nameEndValue, this.#formatDate(this.end)],
    ]) {
      form
        .querySelectorAll(`[name="${CSS.escape(name)}"]`)
        .forEach(input => (input.value = value))
    }
  }

  #rangeKey() {
    return `${this.#formatDate(this.start)}/${this.#formatDate(this.end)}`
  }

  // `date-range-picker:change`, once the range changed. In forms, that's when
  // the calendar closes (picking an end closes it), so a form can submit on it
  // (`date-range-picker:change->form#submit`). Filter menus have no calendar
  // to close, so it's on every pick, including a range's first click.
  #emitChange() {
    this.#syncFormAnchor()
    if (this.#isOpen) return
    const range = this.#rangeKey()
    if (range === this.emittedRange) return
    this.emittedRange = range
    this.dispatch('change', { detail: { start: this.start, end: this.end } })
  }

  #escape(value) {
    return String(value ?? '').replace(
      /[&<>"']/g,
      char =>
        ({
          '&': '&amp;',
          '<': '&lt;',
          '>': '&gt;',
          '"': '&quot;',
          "'": '&#39;',
        })[char]
    )
  }

  #input(which) {
    const popover = this.#isPopover
    const id = which === 'start' ? this.idStartValue : this.idEndValue
    const attributes = {
      name: which === 'start' ? this.nameStartValue : this.nameEndValue,
      placeholder:
        which === 'start'
          ? this.placeholderStartValue
          : this.placeholderEndValue,
      value: which === 'start' ? this.typedStart : this.typedEnd,
      id: id || null,
      'aria-label': which === 'start' ? 'Start date' : 'End date',
      autocomplete: 'off',
      inputmode: 'numeric',
      'data-role': `typed-${which}`,
      // The popover's input group styles type="text"; inline fields use .input
      type: popover ? 'text' : null,
      class: popover ? null : 'input text-center text-base sm:text-sm !px-0.5',
      // The ARIA date picker pattern: a combobox that opens a dialog
      role: popover ? 'combobox' : null,
      'aria-haspopup': popover ? 'dialog' : null,
      'aria-describedby': popover ? `${this.calendarId}-hint` : null,
      'aria-expanded': popover ? 'false' : null,
      'aria-controls': popover ? this.calendarId : null,
    }
    const html = Object.entries(attributes)
      .filter(([, value]) => value !== null)
      .map(([name, value]) => `${name}="${this.#escape(value)}"`)
      .join(' ')
    const flags = [
      this.requiredValue && 'required',
      this.disabledValue && 'disabled',
    ].filter(Boolean)
    return `<input ${html} ${flags.join(' ')} />`
  }

  #template() {
    const popover = this.#isPopover
    return `
      <div class="${popover ? 'w-fit max-w-full' : 'w-full max-w-xl'}">
        <div data-role="inputs" class="${popover ? 'input input-group input-group--date-range' : 'flex items-center gap-2 mb-3'}" ${this.singleValue ? 'hidden' : ''}>
          ${popover ? this.#input('start') : `<div class="relative flex-1">${this.#input('start')}</div>`}
          <span class="text-gray-400 select-none ${popover ? 'text-sm' : ''}">to</span>
          ${popover ? this.#input('end') : `<div class="relative flex-1">${this.#input('end')}</div>`}
        </div>
        <p data-role="error" id="${this.calendarId}-error" aria-live="polite" class="error text-xs ${popover ? 'my-1 w-0 min-w-full' : '-mt-2 mb-2'}" hidden></p>
        ${popover ? `<span id="${this.calendarId}-hint" class="sr-only">Type a date as YYYY-MM-DD, or press Down Arrow to choose from a calendar.</span>` : ''}

        <div data-role="calendar" ${popover ? `id="${this.calendarId}" role="dialog" aria-label="Choose dates" class="menu__content menu__content--2 date-range-calendar"` : ''}>
          <div class="flex items-center justify-between gap-2 pb-2">
            <button type="button" data-role="prev-month" class="pop disabled:opacity-40 disabled:cursor-not-allowed" aria-label="Previous month">←</button>
            <div data-role="month-title" class="text-base font-[700] whitespace-nowrap" aria-live="polite"></div>
            <button type="button" data-role="next-month" class="pop disabled:opacity-40 disabled:cursor-not-allowed" aria-label="Next month">→</button>
          </div>

          <div class="grid grid-cols-7 gap-1 text-center text-xs text-gray-500">
            ${['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'].map(dayName => `<div class="py-1">${dayName}</div>`).join('')}
          </div>

          <div data-role="weeks" class="grid grid-cols-7 gap-0 py-2"></div>
          ${!popover && !this.singleValue && this.filterButtonValue ? '<button type="button" data-action="click->date-range-picker#submitFilter" class="btn w-full">Filter</button>' : ''}
        </div>
      </div>
    `
  }
}
