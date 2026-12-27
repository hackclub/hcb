// Tailwind's `lg` breakpoint, where the sidebar stops being a drawer.
export const DESKTOP = '(min-width: 1024px)'

export function isDesktop() {
  return window.matchMedia(DESKTOP).matches
}
