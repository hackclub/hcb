import React from 'react'
import { createRoot } from 'react-dom/client'
import Wrapped from './components/holiday/Wrapped'

function mountWrapped() {
  const el = document.getElementById('hcb-wrapped-root')
  if (!el || el.dataset.mounted) return
  el.dataset.mounted = 'true'
  const data = JSON.parse(el.dataset.wrapped)
  createRoot(el).render(<Wrapped data={data} />)
}

document.addEventListener('turbo:load', mountWrapped)
if (document.readyState !== 'loading') mountWrapped()
