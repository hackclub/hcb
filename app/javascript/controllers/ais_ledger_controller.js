import { Controller } from '@hotwired/stimulus'

export default class extends Controller {
  static targets = [
    'search',
    'searchClear',
    'searchSubmit',
    'filterToggle',
    'filterMenu',
    'filterOption',
    'exportToggle',
    'exportMenu',
    'chipBar',
    'chipLabel',
    'row',
    'empty',
  ]

  static values = {
    export: Array,
  }

  connect() {
    this.activeFilter = null
    this.appliedQuery = ''
    this.popover = document.getElementById('ais_ledger_popover')

    this.boundPopulatePopover = this.populatePopover.bind(this)
    this.boundOutsideClick = this.handleOutsideClick.bind(this)
    this.boundKeydown = this.handleKeydown.bind(this)

    if (this.popover) {
      this.popover.addEventListener('modal:open', this.boundPopulatePopover)
    }
    document.addEventListener('click', this.boundOutsideClick)
    document.addEventListener('keydown', this.boundKeydown)
  }

  disconnect() {
    if (this.popover) {
      this.popover.removeEventListener('modal:open', this.boundPopulatePopover)
    }
    document.removeEventListener('click', this.boundOutsideClick)
    document.removeEventListener('keydown', this.boundKeydown)
  }

  openRow(event) {
    if (event.target.closest('button, a, input')) return
    if (window.getSelection && window.getSelection().toString().length > 0)
      return

    const trigger = event.currentTarget.querySelector(
      '[data-modal="ais_ledger_popover"]'
    )
    if (trigger) trigger.click()
  }

  populatePopover(event) {
    const trigger = event.detail?.trigger
    const id = trigger?.dataset?.aisLedgerId
    if (!id || !this.popover) return

    const template = this.element.querySelector(
      `template[data-ais-ledger-template="${CSS.escape(id)}"]`
    )
    if (!template) return

    const titleEl = this.popover.querySelector('[data-ais-popover-title]')
    const bodyEl = this.popover.querySelector('[data-ais-popover-body]')

    if (titleEl) {
      titleEl.textContent = trigger.dataset.aisLedgerTitle || 'Transaction'
    }
    if (bodyEl) {
      bodyEl.replaceChildren(template.content.cloneNode(true))
    }
    this.popover.scrollTop = 0
  }

  updateSearchButtons() {
    this.searchSubmitTarget.hidden =
      this.searchTarget.value === this.appliedQuery
    this.searchClearTarget.hidden = !this.appliedQuery
  }

  submitSearch(event) {
    event.preventDefault()
    this.appliedQuery = this.searchTarget.value
    this.updateSearchButtons()
    this.filter()
  }

  filter() {
    const query = this.appliedQuery.trim().toLowerCase()
    let visibleCount = 0
    this.rowTargets.forEach(row => {
      const matchesQuery =
        query.length === 0 || (row.dataset.search || '').includes(query)
      const matchesFilter = this.matchesActiveFilter(row)
      const show = matchesQuery && matchesFilter
      row.hidden = !show
      if (show) visibleCount += 1
    })

    if (this.hasEmptyTarget) {
      this.emptyTarget.hidden = visibleCount > 0
    }
  }

  matchesActiveFilter(row) {
    if (!this.activeFilter) return true
    if (this.activeFilter.kind === 'type') {
      return row.dataset.type === this.activeFilter.value
    }
    if (this.activeFilter.kind === 'tag') {
      const tags = (row.dataset.tags || '').split(',').filter(Boolean)
      return tags.includes(this.activeFilter.value)
    }
    return true
  }

  clearSearch() {
    this.searchTarget.value = ''
    this.searchTarget.form.requestSubmit()
    this.searchTarget.focus()
  }

  toggleFilterMenu(event) {
    event.stopPropagation()
    this.closeExportMenu()
    const open = this.filterMenuTarget.hidden
    this.filterMenuTarget.hidden = !open
    this.filterToggleTarget.setAttribute('aria-expanded', String(open))
  }

  toggleExportMenu(event) {
    event.stopPropagation()
    this.closeFilterMenu()
    const open = this.exportMenuTarget.hidden
    this.exportMenuTarget.hidden = !open
    this.exportToggleTarget.setAttribute('aria-expanded', String(open))
  }

  closeFilterMenu() {
    if (!this.hasFilterMenuTarget) return
    this.filterMenuTarget.hidden = true
    this.filterToggleTarget.setAttribute('aria-expanded', 'false')
  }

  closeExportMenu() {
    if (!this.hasExportMenuTarget) return
    this.exportMenuTarget.hidden = true
    this.exportToggleTarget.setAttribute('aria-expanded', 'false')
  }

  closeMenus() {
    this.closeFilterMenu()
    this.closeExportMenu()
  }

  selectFilter(event) {
    const button = event.currentTarget
    const kind = button.dataset.filterKind
    const value = button.dataset.filterValue
    const label = button.dataset.filterLabel

    if (
      this.activeFilter &&
      this.activeFilter.kind === kind &&
      this.activeFilter.value === value
    ) {
      this.activeFilter = null
    } else {
      this.activeFilter = { kind, value, label }
    }

    this.syncFilterUi()
    this.closeFilterMenu()
    this.filter()
  }

  clearFilter() {
    this.activeFilter = null
    this.syncFilterUi()
    this.filter()
  }

  resetAll() {
    this.activeFilter = null
    this.syncFilterUi()
    this.clearSearch()
  }

  syncFilterUi() {
    this.filterOptionTargets.forEach(option => {
      const selected =
        Boolean(this.activeFilter) &&
        option.dataset.filterKind === this.activeFilter.kind &&
        option.dataset.filterValue === this.activeFilter.value
      option.setAttribute('aria-checked', String(selected))
      option.classList.toggle('menu__action--active', selected)
    })

    if (this.hasChipBarTarget && this.hasChipLabelTarget) {
      if (this.activeFilter) {
        this.chipLabelTarget.textContent = this.activeFilter.label
        this.chipBarTarget.hidden = false
      } else {
        this.chipLabelTarget.textContent = ''
        this.chipBarTarget.hidden = true
      }
    }
  }

  exportCsv() {
    this.closeExportMenu()
    const headers = [
      'Date',
      'Type',
      'Memo',
      'Amount (USD)',
      'Running Balance (USD)',
      'Author',
      'Tags',
    ]
    const escapeCell = value => {
      const text = String(value ?? '')
      return /[",\n]/.test(text) ? `"${text.replace(/"/g, '""')}"` : text
    }
    const lines = [
      headers.join(','),
      ...this.exportValue.map(row =>
        [
          row.date,
          row.type,
          row.memo,
          row.amount_usd,
          row.running_balance_usd,
          row.author || '',
          (row.tags || []).join('; '),
        ]
          .map(escapeCell)
          .join(',')
      ),
    ]
    this.downloadFile(
      lines.join('\n'),
      'meridian-eval-lab-transactions.csv',
      'text/csv;charset=utf-8'
    )
  }

  exportJson() {
    this.closeExportMenu()
    this.downloadFile(
      JSON.stringify(
        {
          organization: 'Meridian Eval Lab',
          transactions: this.exportValue,
        },
        null,
        2
      ),
      'meridian-eval-lab-transactions.json',
      'application/json;charset=utf-8'
    )
  }

  downloadFile(content, filename, mimeType) {
    const blob = new Blob([content], { type: mimeType })
    const url = URL.createObjectURL(blob)
    const link = document.createElement('a')
    link.href = url
    link.download = filename
    document.body.appendChild(link)
    link.click()
    link.remove()
    setTimeout(() => URL.revokeObjectURL(url), 1000)
  }

  handleOutsideClick(event) {
    if (!this.element.contains(event.target)) {
      this.closeMenus()
      return
    }
    if (!event.target.closest('.ais-ledger__menu-wrap')) {
      this.closeMenus()
    }
  }

  handleKeydown(event) {
    if (event.key === 'Escape') {
      this.closeMenus()
      return
    }

    if (
      event.key === '/' &&
      !event.metaKey &&
      !event.ctrlKey &&
      !event.altKey &&
      this.hasSearchTarget &&
      !(this.popover && this.popover.open) &&
      !this.isEditableTarget(event.target) &&
      this.isLedgerVisible()
    ) {
      event.preventDefault()
      this.searchTarget.focus()
    }
  }

  isEditableTarget(target) {
    if (!(target instanceof HTMLElement)) return false
    const tag = target.tagName
    return (
      tag === 'INPUT' ||
      tag === 'TEXTAREA' ||
      tag === 'SELECT' ||
      target.isContentEditable
    )
  }

  isLedgerVisible() {
    const rect = this.element.getBoundingClientRect()
    return rect.top < window.innerHeight && rect.bottom > 0
  }
}
