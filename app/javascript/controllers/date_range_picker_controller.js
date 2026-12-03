import { Controller } from '@hotwired/stimulus'
import {
  autoUpdate,
  computePosition,
  flip,
  offset,
  size,
} from '@floating-ui/dom'
import gsap from 'gsap'
import { addLayer, removeLayer } from '../layers'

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
    min: String,
    max: String,
    required: Boolean,
    // "inline" renders the calendar in place (used in filter menus);
    // "popover" shows it under the inputs on focus (used in forms).
    mode: { type: String, default: 'inline' },
    filterButton: { type: Boolean, default: true },
  }

  connect() {
    this.min = this.#clampDay(this.#parseDate(this.minValue))
    this.max = this.#clampDay(this.#parseDate(this.maxValue))
    this.start = this.#clampDay(this.#parseDate(this.initialStartValue))
    this.end = this.#clampDay(this.#parseDate(this.initialEndValue))
    this.hovered = null
    this.view = this.start || new Date()
    this.typedStart = this.#formatDate(this.start)
    this.typedEnd = this.#formatDate(this.end)
    this.#render()

    // Added to the page only while open, like the menu controller
    this.closeOnOutsideClick = event => {
      if (
        !this.element.contains(event.target) &&
        !this.$calendar?.contains(event.target)
      )
        this.#closePopover()
    }
  }

  disconnect() {
    this.#closePopover({ animate: false })
  }

  get #isPopover() {
    return this.modeValue === 'popover'
  }

  // Opens the calendar like a menu (see menu_controller.js): moved out to the
  // body (or the modal it's in) so the card can't clip it, and positioned
  // under the inputs with floating-ui
  #openPopover() {
    if (!this.#isPopover || this.isOpen) return
    this.isOpen = true

    const anchor = this.$inputs
    const modal = this.element.closest('dialog')
    ;(modal || document.body).appendChild(this.$calendar)
    this.strategy = modal ? 'fixed' : 'absolute'
    Object.assign(this.$calendar.style, {
      position: this.strategy,
      display: 'block',
      opacity: '',
      pointerEvents: '',
      transition: '',
      left: 0,
      top: 0,
    })

    this.#positionPopover(true)
    this.cleanupPosition = autoUpdate(anchor, this.$calendar, () =>
      this.#positionPopover(false)
    )
    addLayer(this, () => this.#closePopover())
    document.addEventListener('click', this.closeOnOutsideClick)
  }

  #positionPopover(firstTime) {
    const calendar = this.$calendar
    computePosition(this.$inputs, calendar, {
      placement: 'bottom-end',
      strategy: this.strategy,
      middleware: [
        offset(10),
        flip({ padding: 4 }),
        size({
          padding: 5,
          apply({ availableHeight, availableWidth, elements }) {
            Object.assign(elements.floating.style, {
              maxHeight: `${availableHeight}px`,
              maxWidth: `${availableWidth}px`,
            })
          },
        }),
      ],
    }).then(({ x, y, placement }) => {
      if (!this.isOpen) return
      Object.assign(calendar.style, { top: `${y}px`, left: `${x}px` })
      if (!firstTime) return
      this.hiddenOffset = { y: placement.includes('top') ? -12 : 12 }
      gsap.from(calendar, { ...this.hiddenOffset, duration: 0.15 })
    })
  }

  #closePopover({ animate = true } = {}) {
    if (!this.isOpen) return
    this.isOpen = false

    const calendar = this.$calendar
    if (animate) {
      calendar.style.pointerEvents = 'none'
      calendar.style.transition = 'opacity 0.15s ease'
      calendar.style.opacity = '0'
      gsap.to(calendar, {
        ...this.hiddenOffset,
        duration: 0.15,
        overwrite: true,
        onComplete: () => {
          if (!this.isOpen) calendar.remove()
        },
      })
    } else {
      calendar.remove()
    }

    this.cleanupPosition?.()
    this.cleanupPosition = undefined
    removeLayer(this)
    document.removeEventListener('click', this.closeOnOutsideClick)
  }

  #isOutOfBounds(day) {
    return (
      (this.min && this.#isBefore(day, this.min)) ||
      (this.max && this.#isBefore(this.max, day))
    )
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

    let match = trimmed.match(/^(\d{4})-(\d{1,2})-(\d{1,2})$/)
    if (match) {
      const [, year, monthStr, dayStr] = match
      const month = +monthStr - 1
      const day = +dayStr
      const parsedDate = new Date(+year, month, day)
      return parsedDate.getMonth() === month && parsedDate.getDate() === day
        ? parsedDate
        : null
    }

    match = trimmed.match(/^(\d{1,2})\/(\d{1,2})\/(\d{4})$/)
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
    if (this.#isPopover) this.$calendar.remove()

    if (this.#isPopover) {
      this.$typedStart.addEventListener('focus', () => this.#openPopover())
      this.$typedEnd.addEventListener('focus', () => this.#openPopover())
    }

    this.$typedStart.addEventListener('input', event => {
      this.typedStart = this.$typedStart.value = this.#formatInputDate(
        event.target.value
      )
    })

    this.$typedEnd.addEventListener('input', event => {
      this.typedEnd = this.$typedEnd.value = this.#formatInputDate(
        event.target.value
      )
    })

    this.$typedStart.addEventListener('blur', () => this.#commitTyped('start'))
    this.$typedEnd.addEventListener('blur', () => this.#commitTyped('end'))

    this.$prevBtn.addEventListener('click', event => {
      event.stopPropagation()
      this.view = this.#addMonths(this.view, -1)
      this.#renderCalendar()
    })
    this.$nextBtn.addEventListener('click', event => {
      event.stopPropagation()
      this.view = this.#addMonths(this.view, 1)
      this.#renderCalendar()
    })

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
      button.setAttribute('aria-label', day.toDateString())
      button.disabled = isDisabled
      button.className = `border-0 relative ${backgroundClasses} ${textClasses} ${isDisabled ? 'opacity-40 cursor-not-allowed' : ''} h-7 select-none text-sm transition-shadow hover:shadow-sm focus:outline-none focus-visible:ring-2 focus-visible:ring-black`
      button.__day = this.#clampDay(day)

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

    this.$typedStart.value = this.#formatDate(this.start)
    this.$typedEnd.value = this.#formatDate(this.end)

    this.#paintHover()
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
      const isHighlighted = this.#inRange(day)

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

    if (!this.start || this.end) {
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

    this.typedStart = this.#formatDate(this.start)
    this.typedEnd = this.#formatDate(this.end)

    const hasMonthChanged =
      this.view.getMonth() !== previousViewMonth ||
      this.view.getFullYear() !== previousViewYear

    if (hasMonthChanged) {
      this.#renderCalendar()
    } else {
      this.$typedStart.value = this.#formatDate(this.start)
      this.$typedEnd.value = this.#formatDate(this.end)
      this.#paintHover()
    }

    this.#emitChange()

    if (this.start && this.end) this.#closePopover()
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

  #commitTyped(whichField) {
    const parsedDate = this.#parseDate(
      whichField === 'start' ? this.typedStart : this.typedEnd
    )
    const inputField =
      whichField === 'start' ? this.$typedStart : this.$typedEnd

    const day = this.#clampDay(parsedDate)

    if (!day || this.#isOutOfBounds(day)) {
      inputField.value = ''
      if (whichField === 'start') this.start = null
      else this.end = null
      this.typedStart = this.#formatDate(this.start)
      this.typedEnd = this.#formatDate(this.end)
      this.#paintHover()
      return
    }

    if (whichField === 'start') {
      if (this.end && this.#isBefore(this.end, day)) this.end = null
      this.start = day
    } else {
      if (this.start && this.#isBefore(day, this.start)) this.start = day
      this.end = day
    }

    const needsRerender =
      this.view.getMonth() !== day.getMonth() ||
      this.view.getFullYear() !== day.getFullYear()

    this.view = day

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

  #emitChange() {
    this.element.dispatchEvent(
      new CustomEvent('daterange:change', {
        bubbles: true,
        detail: { start: this.start, end: this.end },
      })
    )
  }

  #inputAttributes(which) {
    const id = which === 'start' ? this.idStartValue : this.idEndValue
    return [
      'autocomplete="off"',
      'inputmode="numeric"',
      id ? `id="${id}"` : '',
      this.requiredValue ? 'required' : '',
    ].join(' ')
  }

  #template() {
    const popover = this.#isPopover
    return `
      <div class="${popover ? 'w-fit' : 'w-full max-w-xl'}">
        <div data-role="inputs" class="${popover ? 'input !w-fit flex items-center gap-1 py-0' : 'flex items-center gap-2 mb-3'}">
          <div class="relative ${popover ? 'flex-none' : 'flex-1'}">
            <input name="${this.nameStartValue}" class="input text-center text-sm ${popover ? '!w-[6.5rem] !p-0 !border-none !shadow-none !min-h-0 !bg-transparent' : ''}" data-role="typed-start" placeholder="${this.placeholderStartValue}" value="${this.typedStart ?? ''}" ${this.#inputAttributes('start')} />
          </div>
          <span class="text-gray-400 select-none ${popover ? 'text-sm' : ''}">to</span>
          <div class="relative ${popover ? 'flex-none' : 'flex-1'}">
            <input name="${this.nameEndValue}" class="input text-center text-sm ${popover ? '!w-[6.5rem] !p-0 !border-none !shadow-none !min-h-0 !bg-transparent' : ''}" data-role="typed-end" placeholder="${this.placeholderEndValue}" value="${this.typedEnd ?? ''}" ${this.#inputAttributes('end')} />
          </div>
        </div>

        <div data-role="calendar" class="${popover ? 'menu__content menu__content--2' : ''}">
          <div class="flex items-center justify-between pb-2 px-1">
            <button type="button" data-role="prev-month" class="pop">←</button>
            <div data-role="month-title" class="text-lg font-[700]"></div>
            <button type="button" data-role="next-month" class="pop">→</button>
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
