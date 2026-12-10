import {
  autoUpdate,
  computePosition,
  flip,
  offset,
  size,
} from '@floating-ui/dom'
import gsap from 'gsap'
import { addLayer, removeLayer } from './layers'

// Shows `content` under `anchor` like a menu (see menu_controller.js): moved
// out to the body (or the modal it's in) so nothing clips it, positioned with
// floating-ui, and closed by Escape, outside clicks, or `hcb:close-menus`.
// Clicks inside `content` or any of `inside` don't count as outside.
// Returns a function that closes it; `onClose` runs first, while it's still on
// the page.
export function openFloating({
  owner,
  anchor,
  content,
  inside = [anchor],
  placement = 'bottom-start',
  onClose,
}) {
  let isOpen = true
  let hidden = { y: 12 }

  // Outside the modal it opens from, it would be under it; fixed, the modal can't clip it
  const modal = anchor.closest('dialog')
  ;(modal || document.body).appendChild(content)
  const strategy = modal ? 'fixed' : 'absolute'

  // Reopened while still closing: stop that, or it'd remove `content` once done
  gsap.killTweensOf(content)
  content.dataset.turboTemporary = ''
  Object.assign(content.style, {
    position: strategy,
    display: 'block',
    opacity: '',
    pointerEvents: '',
    transition: '',
    transform: '',
    left: 0,
    top: 0,
  })

  const position = firstTime =>
    computePosition(anchor, content, {
      placement,
      strategy,
      middleware: [
        offset(placement.includes('top') ? 0 : 10),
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
      if (!isOpen) return
      Object.assign(content.style, { top: `${y}px`, left: `${x}px` })
      if (!firstTime) return
      hidden = { y: placement.includes('top') ? -12 : 12 }
      // fromTo, not from: gsap remembers where the last close left it
      gsap.fromTo(content, hidden, { y: 0, duration: 0.15 })
    })

  position(true)
  // Not on the content's own resizes, like menu_controller.js: flip can jitter (#8588)
  const stopPositioning = autoUpdate(anchor, content, () => position(false), {
    elementResize: false,
  })
  // A modal scales in as it opens, and while it's scaled, fixed positions are
  // relative to it rather than the window. Opened partway through, the
  // calendar would stay where the scaled modal put it.
  const repositionAfterModal = () => position(false)
  modal?.addEventListener('transitionend', repositionAfterModal)

  const closeOnOutsideClick = event => {
    if (
      !content.contains(event.target) &&
      !inside.some(element => element.contains(event.target))
    )
      close()
  }
  const closeOnRequest = () => close()

  function close({ animate = true } = {}) {
    if (!isOpen) return
    isOpen = false

    onClose?.()

    stopPositioning()
    modal?.removeEventListener('transitionend', repositionAfterModal)
    removeLayer(owner)
    document.removeEventListener('click', closeOnOutsideClick)
    document.removeEventListener('hcb:close-menus', closeOnRequest)

    if (!animate) {
      gsap.killTweensOf(content)
      content.remove()
      return
    }

    // Out the way it came in
    content.style.pointerEvents = 'none'
    content.style.transition = 'opacity 0.15s ease'
    content.style.opacity = '0'
    gsap.to(content, {
      ...hidden,
      duration: 0.15,
      overwrite: true,
      onComplete: () => content.remove(),
    })
  }

  addLayer(owner, () => close())
  document.addEventListener('click', closeOnOutsideClick)
  document.addEventListener('hcb:close-menus', closeOnRequest)

  return close
}
