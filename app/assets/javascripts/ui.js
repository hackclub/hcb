/* global BK, $ */

// eslint-disable-next-line no-unused-vars
const whenViewed = (element, callback) =>
  new IntersectionObserver(([entry]) => entry.isIntersecting && callback(), {
    threshold: 1,
  }).observe(element)

document.addEventListener('turbo:before-fetch-response', async event => {
  // Turbo submits data-turbo-method links from a form appended to <body>
  const { target } = event
  const frame =
    target.closest?.('turbo-frame') ??
    document.getElementById(target.dataset?.turboFrame ?? '')
  if (!frame) return

  // Set by the flash partial, so frame responses without one skip the parse
  const response = event.detail.fetchResponse.response
  if (!response.headers.get('X-Flash')) return

  const flash = new DOMParser()
    .parseFromString(await response.clone().text(), 'text/html')
    .querySelector('#flash-container')
    ?.innerHTML.trim()
  if (!flash) return

  // The sidebar layout has a desktop and a mobile copy of the flash; fill both
  const ids = frame.closest('#shared_popover')
    ? ['shared_popover_flash']
    : ['flash-container', 'flash-container-mobile']
  for (const id of ids) {
    const container = document.getElementById(id)
    if (container) container.innerHTML = flash
  }
})

// Redirects out of a popover lose its frame, so reload it in place once (so errors can't loop)
document.addEventListener('turbo:frame-missing', event => {
  const frame = event.target
  if (!frame.dataset.popoverSrc || frame.dataset.retried) return

  event.preventDefault()
  frame.dataset.retried = 'true'
  frame.src = frame.dataset.popoverSrc
  frame.reload()
})

document.addEventListener('turbo:frame-load', event => {
  delete event.target.dataset.retried
})

$(document).on('click', '[data-behavior~=flash]', function () {
  $(this).fadeOut('medium')
})

$(document).on('keyup', 'action', function (e) {
  if (e.keyCode === 13) {
    return $(e.target).click()
  }
})

const updateAmountPreview = function () {
  const amount = $('[name="invoice[item_amount]"]').val().replace(/,/g, '')
  const previousAmount = BK.s('amount-preview').data('amount') || 0
  if (amount === previousAmount) {
    return
  }
  if (amount > 0) {
    const feePercent = BK.s('amount-preview').data('fee')
    const lFeePercent = (feePercent * 100).toFixed(1)
    const lAmount = BK.money(amount * 100)
    const feeAmount = BK.money(feePercent * amount * 100)
    const revenue = BK.money((1 - feePercent) * amount * 100)
    BK.s('amount-preview').text(
      `${lAmount} - ${feeAmount} (${lFeePercent}% fiscal sponsorship fee) = ${revenue}`
    )
    BK.s('amount-preview').show()
    return BK.s('amount-preview').data('amount', amount)
  } else {
    BK.s('amount-preview').hide()
    return BK.s('amount-preview').data('amount', 0)
  }
}

$(document).on('input', '[name="invoice[item_amount]"]', () =>
  updateAmountPreview()
)

$(document).on('click', function (e) {
  const o = $(BK.openMenuSelector)
  const c = $(e.target).closest('[data-behavior~=menu_toggle]')
  if (o.length > 0 || c.length > 0) {
    BK.toggleMenu(o.length > 0 ? o : c)
    e.stopImmediatePropagation()
  }
})
$(document).keydown(function (e) {
  // Close popover menus on esc
  if (e.keyCode === 27 && $(BK.openMenuSelector).length > 0) {
    return BK.toggleMenu($(BK.openMenuSelector))
  }
})

// Tooltips for anything `.tooltipped`, delegated from the document so they're
// attached once and work for whatever renders later (frames, streams, menus).
// Binding to each element on every frame load stacked another copy of every
// handler each time, so each hover and click got slower the longer a page was
// open.
{
  let mutationObserver = null
  let activeTrigger = null
  let lastTouchTrigger = null
  let lastTouchAt = 0
  const tooltip = () => document.getElementById('tooltip-container')

  const INTERACTIVE_TOOLTIP_SELECTOR =
    'a[href]:not(.disabled):not([disabled]), button:not(:disabled):not(.disabled), input:not(:disabled), select:not(:disabled), textarea:not(:disabled), summary, .pointer:not(.disabled):not([disabled]), [role="button"]:not([aria-disabled="true"]):not(.disabled), [data-controller~="clipboard"], [data-action]'

  const isTappableTooltip = (trigger, target = trigger) => {
    if (!trigger) return false
    if (trigger.classList.contains('tooltipped--tappable')) return true
    if (
      trigger.matches(
        ':disabled, [disabled], .disabled, [aria-disabled="true"]'
      )
    )
      return true
    if (
      target &&
      target !== trigger &&
      target.closest?.(INTERACTIVE_TOOLTIP_SELECTOR)
    )
      return false
    return !trigger.closest(INTERACTIVE_TOOLTIP_SELECTOR)
  }

  const removeTooltips = () => {
    const container = tooltip()
    if (!container || !container.className) return
    container.className = ''
    activeTrigger = null
    // Stop observing when tooltip is closed
    mutationObserver?.disconnect()
    mutationObserver = null
  }

  // The container is `position: fixed`, so these are viewport coordinates:
  // a tooltip on the sticky nav stays put while the page scrolls under it,
  // and one on anything else is re-placed from the scroll listener below.
  const updateTooltipPosition = trigger => {
    const container = tooltip()
    const triggerRect = trigger.getBoundingClientRect()
    const placement =
      [...trigger.classList]
        .map(c => (c.startsWith('tooltipped--') ? c.split('--')[1] : null))
        .find(dir => ['n', 's', 'e', 'w'].includes(dir)) || 'n'
    const offset = 5
    const margin = 8
    const width = container.offsetWidth
    const height = container.offsetHeight
    const centerX = triggerRect.left + (triggerRect.width - width) / 2
    const centerY = triggerRect.top + (triggerRect.height - height) / 2

    const positions = {
      s: () => [centerX, triggerRect.bottom + offset],
      n: () => [centerX, triggerRect.top - height - offset],
      e: () => [triggerRect.right + offset, centerY],
      w: () => [triggerRect.left - width - offset, centerY],
    }

    let [left, top] = (positions[placement] || positions.n)()

    if (
      (placement === 'w' && left < margin) ||
      (placement === 'e' && left + width > window.innerWidth - margin)
    ) {
      left = centerX
      top =
        triggerRect.top - height - offset >= margin
          ? triggerRect.top - height - offset
          : triggerRect.bottom + offset
    }

    if (
      placement === 'n' &&
      top < margin &&
      triggerRect.bottom + offset + height <= window.innerHeight - margin
    ) {
      top = triggerRect.bottom + offset
    } else if (
      placement === 's' &&
      top + height > window.innerHeight - margin &&
      triggerRect.top - offset - height >= margin
    ) {
      top = triggerRect.top - height - offset
    }

    const maxLeft = Math.max(margin, window.innerWidth - width - margin)
    const maxTop = Math.max(margin, window.innerHeight - height - margin)
    left = Math.min(Math.max(left, margin), maxLeft)
    top = Math.min(Math.max(top, margin), maxTop)

    Object.assign(container.style, { left: `${left}px`, top: `${top}px` })
  }

  // The label, plus a keycap for the trigger's `aria-keyshortcuts`, if any.
  const fillTooltip = (container, trigger, label) => {
    container.textContent = label
    const shortcut = trigger.getAttribute('aria-keyshortcuts')?.trim()
    if (!shortcut) return
    const key = document.createElement('kbd')
    key.className = 'tooltip__key'
    key.textContent = shortcut
    container.append(key)
  }

  const showTooltip = trigger => {
    const container = tooltip()
    if (!container) return
    // local-time puts the full date on a <time>'s `title`; show it in our
    // tooltip instead of the browser's
    if (!trigger.hasAttribute('aria-label') && trigger.title) {
      trigger.setAttribute('aria-label', trigger.title)
      trigger.removeAttribute('title')
    }
    const label = trigger.getAttribute('aria-label')?.trim()
    if (!label) return

    container.className = 'active'
    activeTrigger = trigger
    fillTooltip(container, trigger, label)

    // Sync size classes
    ;['tooltipped--lg', 'tooltipped--xl'].forEach(cls => {
      if (trigger.classList.contains(cls)) container.classList.add(cls)
    })

    if (trigger.classList.contains('tooltipped--multiline'))
      container.classList.add('whitespace-pre-wrap')

    updateTooltipPosition(trigger)

    // Observe trigger for aria-label changes
    mutationObserver?.disconnect()
    mutationObserver = new MutationObserver(() => {
      const updatedLabel = trigger.getAttribute('aria-label')?.trim()
      if (updatedLabel) {
        fillTooltip(container, trigger, updatedLabel)
        updateTooltipPosition(trigger)
      }
    })
    mutationObserver.observe(trigger, {
      attributes: true,
      attributeFilter: ['aria-label'],
    })
  }

  // The innermost `.tooltipped` the pointer moved into or out of, as
  // mouseenter and mouseleave would have fired on it
  const crossed = ({ target, relatedTarget }) => {
    const trigger = target.closest?.('.tooltipped')
    return trigger && !trigger.contains(relatedTarget) ? trigger : null
  }

  document.addEventListener('focusin', ({ target }) => {
    const trigger = target.closest?.('.tooltipped')
    if (trigger === target && isTappableTooltip(trigger)) showTooltip(trigger)
  })
  document.addEventListener('focusout', ({ target }) => {
    if (target === activeTrigger) removeTooltips()
  })
  document.addEventListener('keydown', ({ key }) => {
    if (key === 'Escape' && activeTrigger) removeTooltips()
  })
  document.addEventListener('mouseover', event => {
    if (window.innerWidth < 768) return
    const trigger = crossed(event)
    if (trigger) showTooltip(trigger)
  })
  document.addEventListener('mouseout', event => {
    if (window.innerWidth < 768) return
    if (crossed(event)) removeTooltips()
  })
  document.addEventListener(
    'touchstart',
    ({ target }) => {
      const trigger = target.closest?.('.tooltipped')
      if (!isTappableTooltip(trigger, target)) return
      lastTouchTrigger = trigger
      lastTouchAt = Date.now()
      if (activeTrigger === trigger) {
        removeTooltips()
      } else {
        showTooltip(trigger)
      }
    },
    { passive: true }
  )
  document.addEventListener('click', ({ target }) => {
    const trigger = target.closest?.('.tooltipped')
    if (trigger && isTappableTooltip(trigger, target)) {
      // touchstart already toggled it. A mouse click only opens it, as hover or
      // focus may have just done, so it never closes under the pointer.
      const fromRecentTouch =
        trigger === lastTouchTrigger && Date.now() - lastTouchAt < 500
      if (!fromRecentTouch) showTooltip(trigger)
      return
    }
    if (!target.closest?.('#tooltip-container')) removeTooltips()
  })
  // Captured so scrolls inside a nested container (a sidebar, a modal)
  // count too; they don't bubble.
  document.addEventListener(
    'scroll',
    () => {
      if (activeTrigger) updateTooltipPosition(activeTrigger)
    },
    { capture: true, passive: true }
  )
  document.addEventListener('turbo:before-visit', removeTooltips)
  window.addEventListener('beforeunload', removeTooltips)
  document.addEventListener('turbo:frame-load', removeTooltips)

  // Delegated, so there's nothing to attach; kept for callers that still ask
  window.attachTooltipListener = () => {}
}

// focus on the input when clicking on the input-group, but not when the
// click was on a field (a group can have more than one, like a date range).
// Delegated: groups in lazily loaded frames (a modal's form) come after turbo:load.
$(document).on('click', '.input-group', e => {
  if (e.target.closest('input, select, textarea, button')) return
  e.currentTarget.querySelector('input')?.focus()
})

$(document).on('turbo:load', function () {
  if (window.location !== window.parent.location) {
    $('[data-behavior~=hide_iframe]').hide()
  }

  BK.s('autohide').hide()

  // login code sanitization
  $(document).on('keyup change', "input[name='login_code']", function () {
    const currentVal = $(this).val()
    let newVal = currentVal.replace(/[^0-9]+/g, '')

    // truncate if more than 6 digits
    if (newVal.length >= 6 + 6) {
      newVal = newVal.slice(-6)
    } else if (newVal.length > 6) {
      newVal = newVal.substring(0, 6)
    }

    // split code into two groups of three digits; separated with a dash
    if (newVal.length > 3) {
      newVal = newVal.slice(0, 3) + '-' + newVal.slice(3)
    }

    // Allow a dash to be typed as the 4th character
    if (currentVal.at(3) === '-' && currentVal.length === 4) {
      newVal += '-'
    }

    $(this).val(newVal)
  })

  $('input[data-behavior~=prevent_whitespace]').on({
    keydown: function (e) {
      if (e.which === 32) return false
    },
    change: function () {
      this.value = this.value.replace(/\s/g, '')
    },
  })

  $('textarea:not([data-behavior~=no_autosize])')
    .each(function () {
      $(this).css({
        height: `${this.scrollHeight + 1}px`,
      })
    })
    .on('input', function () {
      this.style.height = 'auto'
      this.style.height = this.scrollHeight + 1 + 'px'
    })

  // Popover menus
  BK.openMenuSelector = '[data-behavior~=menu_toggle][aria-expanded=true]'
  BK.toggleMenu = function (m) {
    // The menu content might either be a child or a sibling of the button.
    $(m).find('[data-behavior~=menu_content]').slideToggle(100)
    $(m).siblings('[data-behavior~=menu_content]').slideToggle(100)

    const o = $(m).attr('aria-expanded') === 'true'
    return $(m).attr('aria-expanded', !o)
  }

  if (BK.thereIs('shipping_address_inputs')) {
    const shippingInputs = BK.s('shipping_address_inputs')
    const physicalInput = $('#stripe_card_card_type_physical')
    const virtualInput = $('#stripe_card_card_type_virtual')
    $(physicalInput).on('change', e => {
      if (e.target.checked) shippingInputs.slideDown()
    })
    $(virtualInput).on('change', e => {
      if (e.target.checked) shippingInputs.slideUp()
    })
  }

  if (BK.thereIs('accounts_list')) {
    $('.account-header').on('click', function () {
      var accountContainer = $(this).closest('.account-container')
      var aliasesContainer = accountContainer.find('.account-aliases')
      aliasesContainer.slideToggle()
      $(this).toggleClass('rotated')
    })
    $('.alias-new').on('click', function () {
      var accountContainer = $(this).closest('.account-container')
      var newAliasForm = accountContainer.find('.alias-form')
      var creationAlias = accountContainer.find('.alias-creation')
      newAliasForm.slideDown()
      creationAlias.slideUp()
    })
    $('.alias-cancel').on('click', function () {
      var accountContainer = $(this).closest('.account-container')
      var newAliasForm = accountContainer.find('.alias-form')
      newAliasForm.slideUp()
      var creationAlias = accountContainer.find('.alias-creation')
      creationAlias.slideDown()
    })
    $('.alias-save').on('click', function () {
      var accountContainer = $(this).closest('.account-container')
      var creationAlias = accountContainer.find('.alias-creation')
      var newAliasForm = accountContainer.find('.alias-form')
      creationAlias.slideDown()
      newAliasForm.slideUp()
    })
    $('.alias-delete').on('click', function () {
      var thisAlias = $(this).closest('.alias-container')
      thisAlias.toggleClass('error')
      thisAlias.slideUp()
    })
  }

  if (BK.s('reimbursement_report_create_form_type_selection').length) {
    const dropdownInput = $('#reimbursement_report_user_email')
    const dropdownInputLabel = $('label[for="reimbursement_report_user_email"]')
    const emailInput = $('#reimbursement_report_email')
    const emailInputLabel = $('label[for="reimbursement_report_email"]')
    const maxInput = $('#reimbursement_report_maximum_amount_wrapper')
    const reviewerInput = $('#reimbursement_report_reviewer_id')
    const inviteInput = $('#reimbursement_report_invite_message_wrapper')

    const forMyselfInput = $('#reimbursement_report_for_myself')
    const forOrganizerInput = $('#reimbursement_report_for_organizer')
    const forExternalInput = $('#reimbursement_report_for_external')

    const externalInputWrapper = $('#external_contributor_wrapper')
    const currencyWrapper = $('#currency_wrapper')

    const hideAllInputs = () =>
      [
        dropdownInput,
        dropdownInputLabel,
        emailInput,
        emailInputLabel,
        maxInput,
        inviteInput,
      ].forEach(input => input.hide())
    hideAllInputs()

    externalInputWrapper.slideUp()

    // Invitations default to the inviter as reviewer, but you shouldn't review your own report
    const setReviewerDefault = forSomeoneElse => {
      const inviteDefault = reviewerInput.data('invite-default')
      if (!inviteDefault) return

      if (forSomeoneElse && !reviewerInput.val()) {
        reviewerInput.val(inviteDefault)
      } else if (!forSomeoneElse && reviewerInput.val() === inviteDefault) {
        reviewerInput.val('')
      }
    }

    $(forMyselfInput).on('change', e => {
      if (e.target.checked) {
        externalInputWrapper.slideUp({
          complete: hideAllInputs,
        })
        currencyWrapper.slideDown()
        emailInput.val(emailInput[0].attributes['value'].value)
        setReviewerDefault(false)
      }
    })

    $(forOrganizerInput).on('change', e => {
      if (e.target.checked) {
        emailInput.val(dropdownInput.val())
        setReviewerDefault(true)
        externalInputWrapper.slideUp({
          complete: () => {
            dropdownInputLabel.show()
            dropdownInput.show()
            maxInput.show()
            inviteInput.hide()
            emailInput.hide()
            emailInputLabel.hide()
            externalInputWrapper.slideDown()
          },
        })
        currencyWrapper.slideUp()
      }
    })

    $(forExternalInput).on('change', e => {
      if (e.target.checked) {
        setReviewerDefault(true)
        externalInputWrapper.slideUp({
          complete: () => {
            emailInput.val('')
            dropdownInputLabel.hide()
            dropdownInput.hide()
            emailInputLabel.show()
            emailInput.show()
            maxInput.show()
            inviteInput.show()
            externalInputWrapper.slideDown()
          },
        })
        currencyWrapper.slideUp()
      }
    })

    $(dropdownInput).on('change', e => {
      emailInput.val(e.target.value)
    })
  }

  $('[data-behavior~=mention]').on('click', e => {
    BK.s('comment').val(
      `${
        BK.s('comment').val() + (BK.s('comment').val().length > 0 ? ' ' : '')
      }${e.target.dataset.mentionValue || e.target.innerText}`
    )
    BK.s('comment')[0].scrollIntoView()
  })

  document.body.addEventListener('keydown', e => {
    const el = document.querySelector('[data-behavior~=search]')
    if (el && e.key === '/') {
      // if a text input is focused, don't trigger the search
      if (document.activeElement.tagName === 'INPUT') return
      if (document.activeElement.tagName === 'TEXTAREA') return
      // if a modal is open, don't trigger the search
      if (document.querySelector('dialog.modal[open]')) return
      e.preventDefault()
      el.focus()
      // move the cursor to the end of the input
      el.setSelectionRange(el.value.length, el.value.length)
    }
  })

  const tiltElement = $('[data-behavior~=hover_tilt]')
  const enableTilt = () =>
    tiltElement.tilt({
      maxTilt: 15,
      speed: 400,
      perspective: 1500,
      glare: true,
      maxGlare: 0.25,
    })
  const disableTilt = () => tiltElement.tilt.destroy.call(tiltElement)
  const setTilt = function () {
    if (window.matchMedia('(prefers-reduced-motion: reduce)').matches) {
      return disableTilt()
    } else {
      disableTilt() // disable it, then enable it.
      return enableTilt()
    }
  }
  setTilt()
  return window
    .matchMedia('(prefers-reduced-motion: reduce)')
    .addListener(() => setTilt())
})

$(document).on(
  'keydown',
  '[data-behavior~=ctrl_enter_submit]',
  function (event) {
    if (!(event.ctrlKey || event.metaKey) || event.key != 'Enter') return

    const form = this.form || this.closest('form')
    if (!form) return
    event.preventDefault()

    // Submit with the form's default button, as Enter in a text field does,
    // so its data-turbo-confirm still asks and a disabled one still blocks
    const submitter = [...form.elements].find(el => el.type === 'submit')
    if (submitter?.disabled) return
    form.requestSubmit(submitter)
  }
)

$(document).on('focus', '[data-behavior~=select_if_empty]', function (event) {
  if (event.target.value === '0.00') {
    event.target.select()
  }
})

document.addEventListener('turbo:load', () => {
  if (window.self === window.top) {
    document.body.classList.remove('embedded')
  }
})

document.addEventListener('turbo:before-stream-render', event => {
  const fallbackToDefaultActions = event.detail.render
  event.detail.render = function (streamElement) {
    if (streamElement.action == 'refresh_link_modals') {
      const turboStreamElements = document.querySelectorAll('turbo-frame')
      turboStreamElements.forEach(element => {
        if (
          element.id.startsWith('link_modal') &&
          window.location.pathname == '/my/inbox'
        ) {
          element.innerHTML = '<strong>Loading...</strong>'
          element.reload()
        }
      })
    } else if (streamElement.action == 'toggle_receipt_bin_pickers') {
      const visible = streamElement.hasAttribute('visible')
      document.querySelectorAll('[data-receipt-bin-picker]').forEach(el => {
        el.hidden = !visible
      })
    } else if (streamElement.action == 'refresh_suggested_pairings') {
      const turboStreamElements = document.querySelectorAll('turbo-frame')
      turboStreamElements.forEach(element => {
        if (element.id.startsWith('suggested_pairings')) {
          element.src = '/my/receipt_bin/suggested_pairings'
          element.reload()
        }
      })
    } else {
      fallbackToDefaultActions(streamElement)
    }
  }
})

let hankIndex = 0
$(document).on('keydown', function (e) {
  if (e.originalEvent.key === 'hank'[hankIndex]) {
    hankIndex++
    if (hankIndex === 4) {
      return $('[name="header-logo"]').attr('src', '/hank.png')
    }
  } else {
    return (hankIndex = 0)
  }
})

// Disable scrolling on <input type="number" /> elements
$(document).on('wheel', 'input[type=number]', e => {
  e.preventDefault()
  e.target.blur()
})

if (
  navigator.setAppBadge &&
  window.matchMedia('(display-mode: standalone)').matches
) {
  window.addEventListener('load', async () => {
    const response = await fetch('/my/tasks.json')
    if (!response.redirected) {
      // redirected == the user isn't signed in.
      const { count } = await response.json()
      navigator.setAppBadge(count)
    }
  })
}

function updateScrollFadeClasses(el) {
  if (el.scrollHeight > el.clientHeight) {
    const isScrolledToBottom =
      el.scrollHeight < el.clientHeight + el.scrollTop + 1
    const isScrolledToTop = isScrolledToBottom ? false : el.scrollTop === 0
    el.classList.toggle('is-bottom-overflowing', !isScrolledToBottom)
    el.classList.toggle('is-top-overflowing', !isScrolledToTop)
  }
}

function attachScrollFadeListeners() {
  document.querySelectorAll('.scroll-fade').forEach(scrollable => {
    scrollable.addEventListener('scroll', e => {
      const el = e.currentTarget
      updateScrollFadeClasses(el)
    })

    updateScrollFadeClasses(scrollable)
  })
}

$(document).on('turbo:load', attachScrollFadeListeners)
$(document).on('turbo:frame-load', attachScrollFadeListeners)
$(document).on('turbo:after-stream-render', attachScrollFadeListeners)
