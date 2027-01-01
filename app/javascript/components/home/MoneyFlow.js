import { sankey, sankeyLeft, sankeyLinkHorizontal } from 'd3-sankey'
import PropTypes from 'prop-types'
import React, {
  useEffect,
  useId,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
} from 'react'
import { USDollar, USDollarNoCents } from '../../common/money'
import { useDarkMode } from './utils'

// Node kinds come from BreakdownEngine::MoneyFlow: income → hub → expense, plus a
// net income node on the right when income is higher. When spending is higher the
// right side is taller than the left, as nothing stands in for the balance spent.
// Internal transfers go on to a further column of the organizations they went to.
// Green/red passes contrast on both card surfaces, but its colorblind separation is
// only at the floor, so sides must also stay distinguishable by position and labels.
const COLORS = {
  income: '#0f9d74',
  hub: '#8492a6',
  net_income: '#8492a6',
  expense: '#ec3750',
  destination: '#ec3750',
}

const NODE_WIDTH = 8
// Room for a two-line label between adjacent nodes, however thin they are
const NODE_PADDING = 34
const ROW_HEIGHT = 52
// Below this, there's no room to label the hub beside its bar
const COMPACT_WIDTH = 560
const LABEL_FONT_SIZE = 13
const AVERAGE_CHARACTER_WIDTH = 7
const AMOUNT_CHARACTER_WIDTH = 6.5

const formatShare = share =>
  share < 0.001 ? '<0.1%' : `${(share * 100).toFixed(share < 0.01 ? 1 : 0)}%`

const sumValues = links => links.reduce((sum, link) => sum + link.value, 0)

// A share of its own side's total: the two sides don't add up when spending is
// higher, and the hub's value is the taller side's. Links into the hub are
// income; every other node and link is on the spending side.
const shareOf = (item, hub) => {
  if (!hub || item === hub) return null
  const isIncome =
    item.source !== undefined ? item.target === hub : item.kind === 'income'
  const total = sumValues(isIncome ? hub.targetLinks : hub.sourceLinks)
  return total > 0 ? item.value / total : null
}

const truncate = (text, maxCharacters) =>
  text.length > maxCharacters
    ? `${text.slice(0, Math.max(maxCharacters - 1, 1))}…`
    : text

function useWidth(ref) {
  const [width, setWidth] = useState(0)

  useEffect(() => {
    const observer = new ResizeObserver(([entry]) =>
      setWidth(entry.contentRect.width)
    )
    observer.observe(ref.current)

    return () => observer.disconnect()
  }, [ref])

  return width
}

// Each node's column, as sankeyLeft places it: one past its furthest source
function columnsOf(data) {
  const columns = data.nodes.map(() => 0)
  let changed = true
  while (changed) {
    changed = false
    for (const { source, target } of data.links) {
      if (columns[target] < columns[source] + 1) {
        columns[target] = columns[source] + 1
        changed = true
      }
    }
  }
  return columns
}

function layout(data, width) {
  const compact = width < COMPACT_WIDTH

  const nodesPerColumn = {}
  for (const column of columnsOf(data)) {
    nodesPerColumn[column] = (nodesPerColumn[column] ?? 0) + 1
  }
  const tallestColumn = Math.max(...Object.values(nodesPerColumn), 1)
  const nodesBottom = Math.max(320, tallestColumn * ROW_HEIGHT) - 8
  const height = nodesBottom + 20
  const labelMargin = compact
    ? Math.min(104, Math.max(88, Math.floor(width * 0.3)))
    : width < 720
      ? 104
      : 128
  // Compact charts label the hub above its bar, as there's no room beside it
  const top = compact ? 44 : 24

  const graph = sankey()
    .nodeAlign(sankeyLeft)
    .nodeWidth(NODE_WIDTH)
    .nodePadding(NODE_PADDING)
    // Keep the engine's ordering (largest first, "Other" and "Net income" last)
    .nodeSort(null)
    .linkSort(null)
    .extent([
      [labelMargin, top],
      [width - labelMargin, nodesBottom],
    ])({
    nodes: data.nodes.map(node => ({ ...node })),
    links: data.links.map(link => ({ ...link })),
  })

  const columns = [...new Set(graph.nodes.map(node => node.x0))].sort(
    (a, b) => a - b
  )
  const columnGap =
    columns.length > 1 ? columns[1] - columns[0] - NODE_WIDTH : 0
  const hub = graph.nodes.find(node => node.kind === 'hub')

  return {
    ...graph,
    height,
    compact,
    labelMargin,
    columnGap,
    leftEdge: columns[0],
    rightEdge: columns[columns.length - 1],
    hub,
  }
}

function labelPosition(node, graph) {
  const isOuterColumn =
    node.x0 === graph.leftEdge || node.x0 === graph.rightEdge
  const space = isOuterColumn ? graph.labelMargin : graph.columnGap

  if (node.kind === 'hub' && graph.compact) {
    return {
      x: (node.x0 + node.x1) / 2,
      y: node.y0 - 26,
      anchor: 'middle',
      maxWidth: graph.columnGap * 2,
    }
  }

  const onLeft = node.x0 === graph.leftEdge || node.kind === 'hub'

  return {
    x: onLeft ? node.x0 - 6 : node.x1 + 6,
    y: (node.y0 + node.y1) / 2 - 2,
    anchor: onLeft ? 'end' : 'start',
    maxWidth: space - 12,
  }
}

function NodeLabel({ node, graph, colors }) {
  const { x, y, anchor, maxWidth } = labelPosition(node, graph)
  const maxCharacters = Math.floor(maxWidth / AVERAGE_CHARACTER_WIDTH)
  const amount = USDollarNoCents.format(node.value)
  const share = shareOf(node, graph.hub)
  const amountWithShare =
    share === null ? amount : `${amount} (${formatShare(share)})`
  const fitsShare = amountWithShare.length * AMOUNT_CHARACTER_WIDTH <= maxWidth

  return (
    <text
      x={x}
      y={y}
      textAnchor={anchor}
      fontSize={LABEL_FONT_SIZE}
      fill={colors.text}
      stroke={colors.surface}
      strokeWidth={4}
      strokeLinejoin="round"
      paintOrder="stroke"
      style={{ pointerEvents: 'none' }}
    >
      <tspan fontWeight={600}>{truncate(node.name, maxCharacters)}</tspan>
      <tspan x={x} dy={16} fontSize={12} fill={colors.secondary}>
        {fitsShare ? amountWithShare : amount}
      </tspan>
    </text>
  )
}

NodeLabel.propTypes = {
  node: PropTypes.object.isRequired,
  graph: PropTypes.object.isRequired,
  colors: PropTypes.object.isRequired,
}

const TOOLTIP_EDGE_GAP = 4
const TOOLTIP_CURSOR_GAP = 12

const clamp = (value, min, max) => Math.max(min, Math.min(value, max))

function FlowTooltip({ hovered, hub, containerWidth, containerHeight }) {
  const ref = useRef(null)
  const [size, setSize] = useState({ width: 0, height: 0 })

  // Measured before paint so the tooltip can be kept inside the card, which clips overflow
  useLayoutEffect(() => {
    if (ref.current) {
      setSize({
        width: ref.current.offsetWidth,
        height: ref.current.offsetHeight,
      })
    }
  }, [hovered?.item, containerWidth])

  if (!hovered) return null

  const { item, x, y } = hovered
  const left = clamp(
    x - size.width / 2,
    TOOLTIP_EDGE_GAP,
    containerWidth - size.width - TOOLTIP_EDGE_GAP
  )
  // Above the cursor when there's room, otherwise below it: a long "Other"
  // breakdown over a node near the top would be cut off by the card
  const above = y - TOOLTIP_CURSOR_GAP - size.height
  const top = clamp(
    above >= TOOLTIP_EDGE_GAP ? above : y + TOOLTIP_CURSOR_GAP,
    TOOLTIP_EDGE_GAP,
    containerHeight - size.height - TOOLTIP_EDGE_GAP
  )
  const isLink = item.source !== undefined
  const title = isLink ? `${item.source.name} → ${item.target.name}` : item.name
  const share = shareOf(item, hub)

  return (
    <div
      ref={ref}
      role="tooltip"
      style={{
        position: 'absolute',
        left,
        top,
        pointerEvents: 'none',
        width: 'max-content',
        maxWidth: containerWidth - TOOLTIP_EDGE_GAP * 2,
        color: 'white',
        background: '#1f2d3d',
        borderRadius: '8px',
        padding: '0.25rem 0.75rem',
        boxShadow:
          '0 0 2px 0 rgba(0, 0, 0, 0.0625), 0 4px 8px 0 rgba(0, 0, 0, 0.125)',
        zIndex: 10,
      }}
    >
      <div style={{ fontWeight: 600 }}>{title}</div>
      <div>
        {USDollar.format(item.value)}
        {share !== null && (
          <span style={{ opacity: 0.8 }}> ({formatShare(share)})</span>
        )}
      </div>
      {!isLink && item.breakdown?.length > 0 && (
        <table
          style={{
            margin: '0.25rem 0',
            fontSize: '0.875em',
            borderCollapse: 'collapse',
          }}
        >
          <tbody>
            {/* Tighter than the page's table rows, so a long list stays short enough to fit */}
            {item.breakdown.map(({ name, value }) => (
              <tr key={name} style={{ border: 0 }}>
                <td style={{ padding: '0 1rem 0 0', opacity: 0.8 }}>{name}</td>
                <td style={{ padding: 0, textAlign: 'right' }}>
                  {USDollar.format(value)}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </div>
  )
}

FlowTooltip.propTypes = {
  hovered: PropTypes.shape({
    item: PropTypes.object,
    x: PropTypes.number,
    y: PropTypes.number,
  }),
  hub: PropTypes.object,
  containerWidth: PropTypes.number.isRequired,
  containerHeight: PropTypes.number.isRequired,
}

export default function MoneyFlow({ data }) {
  const isDark = useDarkMode()
  const containerRef = useRef(null)
  const width = useWidth(containerRef)
  const gradientPrefix = `money-flow-${useId().replace(/:/g, '')}`
  const [hovered, setHovered] = useState(null)

  const graph = useMemo(
    () => (width > 0 ? layout(data, width) : null),
    [data, width]
  )

  // Labels can sit over ribbons, so the amounts are darker than the usual muted
  // text: at least 5.4:1 against a ribbon of any color, in either theme
  const colors = {
    text: isDark ? '#e0e6ed' : '#1f2d3d',
    secondary: isDark ? '#c0ccda' : '#3c4858',
    surface: isDark ? '#252429' : '#ffffff',
  }

  const hoverAt = item => event => {
    const bounds = containerRef.current.getBoundingClientRect()
    setHovered({
      item,
      x: event.clientX - bounds.left,
      y: event.clientY - bounds.top,
    })
  }

  const isActive = link =>
    !hovered ||
    hovered.item === link ||
    hovered.item === link.source ||
    hovered.item === link.target

  return (
    <div ref={containerRef} style={{ position: 'relative', width: '100%' }}>
      {graph && (
        <svg
          width={width}
          height={graph.height}
          role="img"
          aria-label={`Money flow: ${USDollarNoCents.format(graph.hub?.value ?? 0)} through ${graph.hub?.name}`}
          onMouseLeave={() => setHovered(null)}
        >
          <defs>
            {graph.links.map(link => (
              <linearGradient
                key={link.index}
                id={`${gradientPrefix}-${link.index}`}
                gradientUnits="userSpaceOnUse"
                x1={link.source.x1}
                x2={link.target.x0}
              >
                <stop offset="0%" stopColor={COLORS[link.source.kind]} />
                <stop offset="100%" stopColor={COLORS[link.target.kind]} />
              </linearGradient>
            ))}
          </defs>

          <g fill="none">
            {graph.links.map(link => (
              <g key={link.index}>
                <path
                  d={sankeyLinkHorizontal()(link)}
                  stroke={`url(#${gradientPrefix}-${link.index})`}
                  strokeWidth={Math.max(link.width, 1)}
                  strokeOpacity={
                    hovered?.item === link ? 0.6 : isActive(link) ? 0.35 : 0.1
                  }
                  style={{ transition: 'stroke-opacity 150ms' }}
                />
                {/* Wider invisible stroke so thin ribbons are still easy to hover */}
                <path
                  d={sankeyLinkHorizontal()(link)}
                  stroke="transparent"
                  strokeWidth={Math.max(link.width, 12)}
                  onMouseMove={hoverAt(link)}
                />
              </g>
            ))}
          </g>

          <g>
            {graph.nodes.map(node => (
              <rect
                key={node.index}
                x={node.x0}
                y={node.y0}
                width={node.x1 - node.x0}
                height={Math.max(node.y1 - node.y0, 1)}
                rx={2}
                fill={COLORS[node.kind]}
                onMouseMove={hoverAt(node)}
              />
            ))}
          </g>

          <g>
            {graph.nodes.map(node => (
              <NodeLabel
                key={node.index}
                node={node}
                graph={graph}
                colors={colors}
              />
            ))}
          </g>
        </svg>
      )}

      <FlowTooltip
        hovered={hovered}
        hub={graph?.hub}
        containerWidth={width}
        containerHeight={graph?.height ?? 0}
      />

      <table className="sr-only">
        <caption>Money flow</caption>
        <thead>
          <tr>
            <th scope="col">From</th>
            <th scope="col">To</th>
            <th scope="col">Amount</th>
          </tr>
        </thead>
        <tbody>
          {data.links.map((link, i) => (
            <tr key={i}>
              <td>{data.nodes[link.source].name}</td>
              <td>{data.nodes[link.target].name}</td>
              <td>{USDollar.format(link.value)}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  )
}

MoneyFlow.propTypes = {
  data: PropTypes.shape({
    nodes: PropTypes.arrayOf(
      PropTypes.shape({
        name: PropTypes.string,
        kind: PropTypes.oneOf([
          'income',
          'hub',
          'expense',
          'net_income',
          'destination',
        ]),
        breakdown: PropTypes.arrayOf(
          PropTypes.shape({ name: PropTypes.string, value: PropTypes.number })
        ),
      })
    ),
    links: PropTypes.arrayOf(
      PropTypes.shape({
        source: PropTypes.number,
        target: PropTypes.number,
        value: PropTypes.number,
      })
    ),
  }).isRequired,
}
