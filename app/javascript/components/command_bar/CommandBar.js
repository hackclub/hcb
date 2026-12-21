/* eslint react/prop-types:0 */

import React, { useState, useEffect, useRef } from 'react'
import {
  KBarProvider,
  KBarPortal,
  KBarPositioner,
  KBarAnimator,
  useRegisterActions,
  Priority,
  useKBar,
  useMatches,
} from 'kbar'
import { initalActions, adminActions, generateEventActions } from './actions'
import { KBarInput } from './input'
import { RenderResults } from './results'
import { generateResultActions } from './search/results'
import Icon from '@hackclub/icons'
import { preload } from '../icons/SvgIcon'

export default function CommandBar({
  admin = false,
  admin_override_pretend = false,
  adminUrls = {},
  has_followed_events = false,
  admin_redesign = false,
}) {
  return (
    <div style={{ position: 'relative', zIndex: '100000000' }}>
      <KBarProvider
        actions={[
          ...initalActions.filter(
            a => a.id !== 'my-feed' || has_followed_events
          ),
          ...(admin || admin_override_pretend
            ? adminActions(adminUrls, !admin && admin_override_pretend).filter(
                a => a.id !== 'admin-home' || admin_redesign
              )
            : []),
        ]}
        options={{
          disableScrollbarManagement: true,
          disableDocumentLock: true,
          callbacks: {
            onOpen: rememberOpener,
            onClose: refocusOpener,
            // Picking one goes somewhere else, so there's nothing to go back to
            onSelectAction: () => (opener = null),
          },
        }}
      >
        <ButtonTrigger />
        <OrganizationActions />
        <KBarPortal>
          {/* Over modals, and looks after its own focus (app/javascript/modal.js) */}
          <KBarPositioner
            data-above-modals
            style={{ zIndex: 3000, backgroundColor: 'var(--kbar-dim)' }}
          >
            <SearchAndResults />
          </KBarPositioner>
        </KBarPortal>
      </KBarProvider>
    </div>
  )
}

// What had focus when it opened, which closing would otherwise leave on <body>
// (out of a modal it was opened over)
let opener = null
const rememberOpener = () => (opener = document.activeElement)
function refocusOpener() {
  const element = opener
  opener = null
  // Once it's gone, with the focus it had
  setTimeout(() => {
    if (
      element?.isConnected &&
      (!document.activeElement || document.activeElement === document.body)
    )
      element.focus({ preventScroll: true })
  }, 250)
}

const ButtonTrigger = () => {
  const { query } = useKBar()
  document
    .querySelectorAll(`[data-behavior="command_bar_trigger"]`)
    .forEach(trigger => {
      trigger.onclick = function () {
        // kbar only calls `onOpen` for its shortcut
        rememberOpener()
        query.toggle()
      }
    })
}

const animatorStyle = {
  maxWidth: '600px',
  width: '100%',
  background: 'var(--kbar-background)',
  color: 'var(--kbar-foreground)',
  borderRadius: 'var(--radius-xl)',
  overflow: 'hidden',
  boxShadow: 'var(--shadow-modal)',
}

function EmptyState() {
  const { results } = useMatches()

  return (
    results.length === 0 && (
      <div className="text-center font-semibold pt-4 pb-5">
        <img
          src="/dino_leaping_for_money.svg"
          className="dino-svg mb-4 mx-auto w-100 block max-w-40"
        />
        No results found
      </div>
    )
  )
}

// Lives outside KBarPortal, which unmounts its children whenever the bar
// closes, so the organizations are fetched once, the first time it opens,
// rather than every time it opens.
function OrganizationActions() {
  const [actions, setActions] = useState([])
  const requested = useRef(false)
  const { showing } = useKBar(state => ({
    showing: state.visualState !== 'hidden',
  }))

  useRegisterActions(actions, [actions])

  useEffect(() => {
    if (!showing || requested.current) return
    requested.current = true

    preload(
      '/icons/hashtag.svg',
      '/icons/cheque.svg',
      '/icons/perks.svg',
      '/icons/receipt.svg',
      '/icons/reimbursement.svg',
      '/icons/wise.svg',
      '/icons/column.svg'
    )

    fetch('/events.json')
      .then(response => {
        if (!response.ok) throw new Error(`HTTP ${response.status}`)
        return response.json()
      })
      .then(data => setActions(generateEventActions(data)))
      .catch(error => {
        console.error('Error:', error)
        requested.current = false // Try again the next time it opens
      })
  }, [showing])

  return null
}

function SearchAndResults() {
  const [actions, setActions] = useState([])
  const { search, searching, searched, searchedFor, currentRootActionId } =
    useKBar(state => {
      return {
        state,
        search: state.currentRootActionId?.startsWith('search')
          ? state.searchQuery
          : null,
        searching: state.currentRootActionId?.startsWith('search'),
        searched: state.currentRootActionId?.startsWith('results:'),
        searchedFor: state.currentRootActionId?.startsWith('results:')
          ? state.currentRootActionId?.replace('results: ', '')
          : '',
        currentRootActionId: state.currentRootActionId,
      }
    })

  useRegisterActions(actions, [actions])

  useEffect(() => {
    if (search != null) {
      setActions([
        ...actions.filter(
          a =>
            !a.id?.startsWith('results:') && !a.parent?.startsWith('results:')
        ),
        ...(search != ''
          ? [
              {
                id: 'search',
                name: 'Search',
                keywords: 'search',
                icon: <Icon glyph="search" size={16} />,
                priority: Priority.HIGH,
              },
              {
                id: `results: ${search}`,
                parent: currentRootActionId,
                name: `Loading...`,
                keywords: search,
                priority: Priority.HIGH,
              },
            ]
          : []),
      ])
    }
  }, [search])

  useEffect(() => {
    async function fetchResults() {
      try {
        const response = await fetch(`/search.json?query=${searchedFor}`)
        if (response.ok) {
          const data = await response.json()
          if (data.error) {
            setActions([
              ...actions,
              {
                id: 'search',
                parent: `results: ${searchedFor}`,
                jsx: (
                  <span style={{ color: '#8492a6' }}>
                    Error: {data.error} Try again?
                  </span>
                ),
                name: 'error',
                label: 'Search...',
                keywords: 'search',
                icon: <Icon glyph="important" size={16} color="#8492a6" />,
                priority: Priority.LOW,
              },
            ])
          } else {
            let generatedActions = generateResultActions(data, searchedFor)
            setActions([
              ...actions,
              ...generatedActions,
              {
                id: 'search',
                parent: `results: ${searchedFor}`,
                name: generatedActions.length > 0 ? 'new search' : 'error',
                jsx: (
                  <span style={{ color: '#8492a6' }}>
                    Not what you were looking for? Make a new search.
                  </span>
                ),
                label: 'Search...',
                keywords: 'search',
                icon: <Icon glyph="search" size={16} color="#8492a6" />,
                priority: Priority.LOW,
              },
            ])
          }
        }
      } catch {
        setActions([
          ...actions.filter(a => !a.id?.startsWith('loading')),
          {
            id: 'search',
            parent: `results: ${searchedFor}`,
            jsx: (
              <span style={{ color: '#8492a6' }}>
                An unexpected error occurred. Try again?
              </span>
            ),
            name: 'error',
            label: 'Search...',
            keywords: 'error',
            icon: <Icon glyph="important" size={16} color="#8492a6" />,
            priority: Priority.LOW,
          },
        ])
      }
    }

    if (searched == true) {
      fetchResults()
    }
  }, [searched])

  return (
    <KBarAnimator style={animatorStyle}>
      <KBarInput
        defaultPlaceholder={'Search for organizations, pages, actions...'}
        placeholder={
          searched && actions.filter(x => x.id == 'result').length > 0
            ? `Successfully found ${
                actions.filter(x => x.id == 'result').length
              } result${
                actions.filter(x => x.id == 'result').length > 1 ? 's' : ''
              }.`
            : searched && actions.filter(x => x.error).length > 0
              ? searchedFor
              : searched &&
                  actions.filter(
                    x =>
                      x.id == 'search' && x.parent == `results: ${searchedFor}`
                  ).length > 0
                ? 'Found 0 results.'
                : null
        }
        searching={searching}
        searched={searched}
      />
      <RenderResults />
      <EmptyState />
    </KBarAnimator>
  )
}
