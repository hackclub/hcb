import React, { useEffect, useState } from 'react'
import Snowfall from 'react-snowfall'
import { DESKTOP } from '../../breakpoints'

const showSnow = window.matchMedia(
  `${DESKTOP} and (prefers-reduced-motion: no-preference)`
)

export default function Snow() {
  const [enabled, setEnabled] = useState(showSnow.matches)

  useEffect(() => {
    const update = () => setEnabled(showSnow.matches)
    showSnow.addEventListener('change', update)
    return () => showSnow.removeEventListener('change', update)
  }, [])

  return enabled ? <Snowfall snowflakeCount={75} /> : null
}
