import { useEffect, useState } from 'react'

export const generateColor = (index, length, isDark) => {
  // Light max is 80, dark max is 40
  // Light min is 40, dark min is 20

  const lightness = isDark
    ? 40 + (index / length) * 40
    : 60 - (index / length) * 40
  return `hsl(352, 83%, ${lightness}%)`
}

export const useDarkMode = () => {
  const [isDarkMode, setIsDarkMode] = useState(false)

  useEffect(() => {
    const currentTheme = document.documentElement.getAttribute('data-dark')
    setIsDarkMode(currentTheme === 'true')

    // Observer to watch for changes to data-theme attribute
    const observer = new MutationObserver(() => {
      const updatedTheme = document.documentElement.getAttribute('data-dark')
      setIsDarkMode(updatedTheme === 'true')
    })

    observer.observe(document.documentElement, {
      attributes: true,
      attributeFilter: ['data-dark'],
    })

    return () => {
      observer.disconnect()
    }
  }, [])

  return isDarkMode
}

export const useNarrowScreen = (maxWidth = 639) => {
  const [isNarrow, setIsNarrow] = useState(() =>
    typeof window !== 'undefined'
      ? window.matchMedia(`(max-width: ${maxWidth}px)`).matches
      : false
  )

  useEffect(() => {
    const query = window.matchMedia(`(max-width: ${maxWidth}px)`)
    const update = () => setIsNarrow(query.matches)
    update()
    query.addEventListener('change', update)
    return () => query.removeEventListener('change', update)
  }, [maxWidth])

  return isNarrow
}
