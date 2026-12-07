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
    idStart: String,
    idEnd: String,
    // The id of a hint for both fields (the format to type, say)
    describedby: String,
    min: String,
    max: String,
    required: Boolean,
    disabled: Boolean,
    // "inline" renders the calendar in place (inside a menu, say);
    // "popover" shows it under the inputs on focus.
    mode: { type: String, default: 'inline' },
    // The picker's own Filter button, which navigates with the range. Turn it
    // off when a form submits the fields instead (see #keepsTyped).
    filterButton: { type: Boolean, default: true },
  }

  connect() {
    this.min = this.#clampDay(this.#parseDate(this.minValue))
    this.max = this.#clampDay(this.#parseDate(this.maxValue))
    this.start = this.#clampDay(this.#parseDate(this.initialStartValue))
    this.end = this.#clampDay(this.#parseDate(this.initialEndValue))
    this.hovered = null
    // Opens on a month with days you can pick
    this.view = this.#clampToBounds(this.start || this.end || new Date())
    this.typedStart = this.#formatDate(this.start)
    this.typedEnd = this.#formatDate(this.end)
    this.calendarId = `date-range-picker-${Math.random().toString(36).slice(2)}`
    this.emittedRange = this.#rangeKey()
    this.#render()
  }

  disconnect() {
    this.#closePopover({ animate: false })
  }

  get #isPopover() {
    return this.modeValue === 'popover'
  }

  // With its own Filter button, the picker drops a typed date it can't use.
  // Without one, a form submits the fields (Enter does so without a blur), so
  // the date is kept, to be fixed, with a message that blocks submitting it.
  get #keepsTyped() {
    return !this.filterButtonValue
  }

  get #isOpen() {
    return Boolean(this.closeFloating)
  }

  #openPopover() {
    if (!this.#isPopover || this.#isOpen || this.suppressOpen) return

    this.closeFloating = openFloating({
      owner: this,
      anchor: this.$inputs,
      content: this.$calendar,
      inside: [this.element],
      placement: 'bottom-end',
      onClose: () => this.#popoverClosed(),
    })
    this.#setExpanded(true)
  }

  #closePopover(options) {
    this.closeFloating?.(options)
  }

  #popoverClosed() {
    this.closeFloating = null
    this.#setExpanded(false)
    // Closed with only a start picked: that's the change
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
      else if (input === this.$typedEnd) {
        // Read from the field: Enter can submit a start that was never blurred
        const start = this.#clampDay(this.#parseDate(this.$typedStart.value))
        if (start && this.#isBefore(day, start))
          message = `Pick an end date on or after ${this.#formatDate(start)}.`
      }
    }
    input.setCustomValidity(message)
  }

  // Shows which kept date can't be used once it's been left, ahead of the
  // browser's message on submit. Not while it's still being typed.
  #markInvalid() {
    for (const input of [this.$typedStart, this.$typedEnd]) {
      this.#validate(input)
      if (!this.#keepsTyped) continue
      input.setAttribute('aria-invalid', input.validity.customError)
      input.title = input.validationMessage
    }
  }

  // A kept end that the start ruled out (see #commitTyped) may be usable again
  #adoptKeptEnd() {
    if (!this.#keepsTyped || this.end) return
    const end = this.#clampDay(this.#parseDate(this.$typedEnd.value))
    if (end && !(this.start && this.#isBefore(end, this.start))) this.end = end
  }

  #syncInputs() {
    this.$typedStart.value = this.typedStart = this.#formatDate(this.start)
    this.$typedEnd.value = this.typedEnd = this.#formatDate(this.end)
    this.#markInvalid()
  }

  #focusDay(day) {
    if (
      day.getMonth() !== this.view.getMonth() ||
      day.getFullYear() !== this.view.getFullYear()
    ) {
      this.view = day
      this.#renderCalendar()
    }
    this.$dayButtons.find(button => this.#isSameDay(button.__day, day))?.focus()
  }

  #startOfMonth(date) {
    const result = new Date(date)
    result.setDate(1)
    result.setHours(0, 0, 0, 0)
    return result
  }

  #addMonths(date, monthsToAdd) {
    const result = new Date(date)
    result.setMonth(result.getMonth() + monthsToAdd)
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

    for (const [which, input] of [
      ['start', this.$typedStart],
      ['end', this.$typedEnd],
    ]) {
      input.addEventListener('input', event => {
        const value = this.#formatInputDate(event.target.value)
        input.value = value
        if (which === 'start') this.typedStart = value
        else this.typedEnd = value
        // The end's message depends on the start
        this.#validate(this.$typedStart)
        this.#validate(this.$typedEnd)
        input.removeAttribute('aria-invalid')
        input.removeAttribute('title')
        this.#openPopover()
      })
      input.addEventListener('blur', () => this.#commitTyped(which))

      if (!this.#isPopover) continue

      input.addEventListener('focus', () => {
        this.lastInput = input
        this.#openPopover()
      })
      // Already focused (say, after Escape or picking a range): focus won't fire again
      input.addEventListener('click', () => this.#openPopover())
      input.addEventListener('keydown', event => {
        if (event.key !== 'ArrowDown') return
        event.preventDefault()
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

    this.$prevBtn.addEventListener('click', () => {
      this.view = this.#addMonths(this.view, -1)
      this.#renderCalendar()
    })
    this.$nextBtn.addEventListener('click', () => {
      this.view = this.#addMonths(this.view, 1)
      this.#renderCalendar()
    })

    // Arrow keys move between days, across months too
    this.$weeksGrid.addEventListener('keydown', event => {
      const step = { ArrowLeft: -1, ArrowRight: 1, ArrowUp: -7, ArrowDown: 7 }[
        event.key
      ]
      const day = event.target.__day
      if (!step || !day) return
      event.preventDefault()
      const next = this.#shiftDay(day, step)
      if (!this.#isOutOfBounds(next)) this.#focusDay(next)
    })

    if (this.#isPopover) {
      this.$calendar.remove()
      this.element.addEventListener('focusout', this.#closeIfFocusLeft)
      this.$calendar.addEventListener('focusout', this.#closeIfFocusLeft)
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
      const isDisabled = this.#isOutOfBounds(day)

      const backgroundClasses = isInRange
        ? 'bg-info text-white'
        : 'bg-transparent'
      const textClasses = isOutsideCurrentMonth
        ? 'text-gray-400 dark:text-gray-600'
        : 'text-gray-800 dark:text-white'

      const button = document.createElement('button')
      button.type = 'button'
      button.setAttribute('aria-label', this.#dayLabel(day))
      button.disabled = isDisabled
      button.className = `border-0 relative ${backgroundClasses} ${textClasses} ${isDisabled ? 'line-through opacity-40 cursor-not-allowed' : ''} h-7 select-none text-sm transition-shadow hover:shadow-sm focus:outline-none focus-visible:ring-2 focus-visible:ring-black dark:focus-visible:ring-white`
      button.__day = this.#clampDay(day)
      // One tab stop for the grid; arrow keys move between days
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
    const tabStopDay = focusedDay || this.start || this.end || new Date()
    const inView = button =>
      button.__day.getMonth() === this.view.getMonth() &&
      button.__day.getFullYear() === this.view.getFullYear()
    const enabled = this.$dayButtons.filter(button => !button.disabled)
    // Tabbing into the grid lands on that day, or the first day that can be
    // picked in the month shown when it isn't in view or can't be picked
    this.#setTabStop(
      enabled.find(
        button => inView(button) && this.#isSameDay(button.__day, tabStopDay)
      ) ||
        enabled.find(inView) ||
        enabled[0]
    )
    if (focusedDay)
      this.$dayButtons
        .find(button => this.#isSameDay(button.__day, focusedDay))
        ?.focus()

    this.#paintHover()
  }

  // The grid's one tab stop. The focused day always is it, a greyed day from
  // the next month included.
  #setTabStop(target) {
    for (const button of this.$dayButtons)
      button.tabIndex = button === target ? 0 : -1
  }

  // "Saturday, December 5, 2026"
  #dayLabel(day) {
    return day.toLocaleDateString('en-US', {
      weekday: 'long',
      month: 'long',
      day: 'numeric',
      year: 'numeric',
    })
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
      // Not the hover preview: only a picked range is selected
      const isSelected =
        isStart ||
        isEnd ||
        Boolean(this.start && this.end && this.#inRange(day))
      button.setAttribute('aria-pressed', isSelected)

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
  }

  #pickDay(day) {
    if (this.#isOutOfBounds(day)) return

    const previousViewMonth = this.view.getMonth()
    const previousViewYear = this.view.getFullYear()

    if (!this.start && this.end && !this.#isBefore(this.end, day)) {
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

    if (this.#isPopover && this.start && this.end) {
      this.#closePopover()
      // The day that had focus is going away with the calendar
      this.#focusWithoutOpening(this.$typedEnd)
    }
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

    // A date that can't be used is dropped, or kept to be fixed and blocked
    // from submitting (see #keepsTyped and #validate)
    if (!day || (!this.#keepsTyped && this.#isOutOfBounds(day))) {
      this[which] = null
      if (!this.#keepsTyped) {
        input.value = ''
        if (which === 'start') this.typedStart = ''
        else this.typedEnd = ''
      }
      if (which === 'start') this.#adoptKeptEnd()
      this.#markInvalid()
      this.#paintHover()
      return
    }

    // The end gives way when the two are out of order: a kept end stays put
    // with a message, whichever field was typed last. Otherwise the end is
    // cleared, or a typed end becomes the start. (Days clicked out of order
    // just swap, see #pickDay: there's nothing typed to keep.)
    if (which === 'start') {
      if (this.end && this.#isBefore(this.end, day)) {
        this.end = null
        if (!this.#keepsTyped) this.$typedEnd.value = this.typedEnd = ''
      }
      this.start = day
      this.#adoptKeptEnd()
    } else {
      if (this.#keepsTyped && this.start && this.#isBefore(day, this.start)) {
        this.end = null
        this.#markInvalid()
        this.#paintHover()
        return
      }
      if (this.start && this.#isBefore(day, this.start)) {
        this.start = day
        this.$typedStart.value = this.typedStart = this.#formatDate(day)
      }
      this.end = day
    }
    this.#markInvalid()

    const view = this.#clampToBounds(day)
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

  #rangeKey() {
    return `${this.#formatDate(this.start)}/${this.#formatDate(this.end)}`
  }

  // `date-range-picker:change`, once a change is done: a range picked, a date
  // typed, or the calendar closed partway. Not on the first click of a range,
  // so a form can submit on it (`date-range-picker:change->form#submit`).
  #emitChange() {
    if (this.#isOpen && this.start && !this.end) return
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
      class: popover ? null : 'input text-center text-sm !px-0.5',
      'aria-describedby': this.describedbyValue || null,
      'aria-haspopup': popover ? 'dialog' : null,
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
        <div data-role="inputs" class="${popover ? 'input input-group input-group--date-range' : 'flex items-center gap-2 mb-3'}">
          ${popover ? this.#input('start') : `<div class="relative flex-1">${this.#input('start')}</div>`}
          <span class="text-gray-400 select-none ${popover ? 'text-sm' : ''}">to</span>
          ${popover ? this.#input('end') : `<div class="relative flex-1">${this.#input('end')}</div>`}
        </div>

        <div data-role="calendar" ${popover ? `id="${this.calendarId}" role="dialog" aria-label="Choose dates" class="menu__content menu__content--2 date-range-calendar"` : ''}>
          <div class="flex items-center justify-between pb-2 px-1">
            <button type="button" data-role="prev-month" class="pop disabled:opacity-40 disabled:cursor-not-allowed" aria-label="Previous month">←</button>
            <div data-role="month-title" class="text-base font-[700] whitespace-nowrap" aria-live="polite"></div>
            <button type="button" data-role="next-month" class="pop disabled:opacity-40 disabled:cursor-not-allowed" aria-label="Next month">→</button>
          </div>

          <div class="grid grid-cols-7 gap-1 text-center text-xs text-gray-500">
            ${['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'].map(dayName => `<div class="py-1">${dayName}</div>`).join('')}
          </div>

          <div data-role="weeks" class="grid grid-cols-7 gap-0 py-2"></div>
          ${this.filterButtonValue ? '<button type="button" data-action="click->date-range-picker#submitFilter" class="btn w-full">Filter</button>' : ''}
        </div>
      </div>
    `
  }
}
