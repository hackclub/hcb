import PropTypes from 'prop-types'
import React from 'react'
import {
  Bar,
  BarChart,
  CartesianGrid,
  Legend,
  Line,
  LineChart,
  ResponsiveContainer,
  Tooltip,
  XAxis,
  YAxis,
} from 'recharts'
import { useDarkMode } from '../home/utils'

// In this order, and told apart by colorblind readers on HCB's cards. The table
// under each chart covers the lighter ones' contrast.
const COLORS = {
  light: ['#257de0', '#f47230', '#00b894'],
  dark: ['#338ced', '#e76624', '#00a888'],
}

const DAY = 24 * 60 * 60 * 1000
const ROW_HEIGHT = 34

const compact = new Intl.NumberFormat('en-US', {
  notation: 'compact',
  maximumFractionDigits: 1,
})

const formatTick = money => value => {
  const size = compact.format(Math.abs(value))
  return `${value < 0 ? '-' : ''}${money ? '$' : ''}${size}`
}

// As much of the date as the span needs. The query's dates are UTC.
const formatDate = span => at =>
  new Date(at).toLocaleString('en-US', {
    timeZone: 'UTC',
    ...(span <= 2 * DAY
      ? { hour: 'numeric' }
      : span <= 180 * DAY
        ? { month: 'short', day: 'numeric' }
        : { month: 'short', year: 'numeric' }),
  })

// Up to six of the dates there are, so ticks never fall between two points.
const pickTicks = points => {
  const step = Math.ceil(points.length / 6)
  return points.filter((_, index) => index % step === 0).map(point => point.at)
}

const PanelTooltip = ({ active, payload, series, colors }) => {
  const point = active && payload?.[0]?.payload
  if (!point) return null

  return (
    <div
      style={{
        color: 'white',
        background: '#1f2d3d',
        borderRadius: 8,
        padding: '0.35rem 0.75rem',
        maxWidth: 280,
      }}
    >
      <div style={{ opacity: 0.8 }}>{point.label}</div>
      {series.map((name, index) => (
        <div key={index}>
          <span
            style={{
              display: 'inline-block',
              width: 10,
              height: 3,
              marginRight: 6,
              verticalAlign: 'middle',
              background: colors[index],
            }}
          />
          <strong>{point.shown[index]}</strong> {name}
        </div>
      ))}
    </div>
  )
}

PanelTooltip.propTypes = {
  active: PropTypes.bool,
  payload: PropTypes.array,
  series: PropTypes.arrayOf(PropTypes.string).isRequired,
  colors: PropTypes.arrayOf(PropTypes.string).isRequired,
}

export default function PanelChart({ kind, overTime, money, series, points }) {
  const isDark = useDarkMode()
  const colors = isDark ? COLORS.dark : COLORS.light
  const ink = isDark ? '#a9b4c0' : '#5b6876'
  const line = isDark ? '#3b3f47' : '#e4e8ee'
  const surface = isDark ? '#252429' : '#ffffff'

  const data = overTime ? [...points].sort((a, b) => a.at - b.at) : points
  const span = overTime ? data[data.length - 1].at - data[0].at : 0
  const sideways = kind === 'bar' && !overTime

  const tick = { fill: ink, fontSize: 12 }
  const numbers = {
    type: 'number',
    tick,
    tickFormatter: formatTick(money),
    axisLine: false,
    tickLine: false,
  }
  const shared = [
    <Tooltip
      key="tooltip"
      isAnimationActive={false}
      content={<PanelTooltip series={series} colors={colors} />}
      cursor={
        kind === 'line' ? { stroke: ink } : { fill: line, fillOpacity: 0.5 }
      }
    />,
    series.length > 1 && (
      <Legend
        key="legend"
        verticalAlign="top"
        align="left"
        iconType={kind === 'line' ? 'plainline' : 'square'}
        iconSize={12}
        wrapperStyle={{ paddingBottom: 8 }}
        formatter={name => <span style={{ color: ink }}>{name}</span>}
      />
    ),
  ]
  const bars = series.map((name, index) => (
    <Bar
      key={index}
      name={name}
      dataKey={point => point.values[index]}
      fill={colors[index]}
      stroke={surface}
      strokeWidth={series.length > 1 ? 1 : 0}
      maxBarSize={24}
      radius={sideways ? [0, 4, 4, 0] : [4, 4, 0, 0]}
      isAnimationActive={false}
    />
  ))

  if (kind === 'line') {
    return (
      <ResponsiveContainer width="100%" height={260}>
        <LineChart data={data} margin={{ top: 8, right: 16 }}>
          <CartesianGrid vertical={false} stroke={line} />
          <XAxis
            dataKey="at"
            type="number"
            scale="time"
            domain={['dataMin', 'dataMax']}
            ticks={pickTicks(data)}
            tickFormatter={formatDate(span)}
            tick={tick}
            axisLine={{ stroke: line }}
            tickLine={false}
            padding={{ left: 12, right: 12 }}
          />
          <YAxis {...numbers} width={56} />
          {shared}
          {series.map((name, index) => (
            <Line
              key={index}
              name={name}
              type="linear"
              dataKey={point => point.values[index]}
              stroke={colors[index]}
              strokeWidth={2}
              dot={
                data.length <= 24
                  ? { r: 4, fill: colors[index], stroke: surface }
                  : false
              }
              activeDot={{ r: 5, stroke: surface, strokeWidth: 2 }}
              isAnimationActive={false}
            />
          ))}
        </LineChart>
      </ResponsiveContainer>
    )
  }

  if (sideways) {
    const longest = Math.max(...data.map(point => point.label.length))
    const labels = Math.min(Math.max(longest * 7 + 12, 60), 180)
    const height = data.length * ROW_HEIGHT * Math.max(1, series.length * 0.7)

    return (
      <ResponsiveContainer width="100%" height={height + 60}>
        <BarChart data={data} layout="vertical" margin={{ right: 16 }}>
          <CartesianGrid horizontal={false} stroke={line} />
          <XAxis {...numbers} />
          <YAxis
            dataKey="label"
            type="category"
            width={labels}
            interval={0}
            tick={tick}
            tickFormatter={label =>
              label.length > 24 ? `${label.slice(0, 23)}…` : label
            }
            axisLine={{ stroke: line }}
            tickLine={false}
          />
          {shared}
          {bars}
        </BarChart>
      </ResponsiveContainer>
    )
  }

  return (
    <ResponsiveContainer width="100%" height={260}>
      <BarChart data={data} margin={{ top: 8, right: 16 }}>
        <CartesianGrid vertical={false} stroke={line} />
        <XAxis
          dataKey="at"
          tickFormatter={formatDate(span)}
          tick={tick}
          axisLine={{ stroke: line }}
          tickLine={false}
          minTickGap={16}
        />
        <YAxis {...numbers} width={56} />
        {shared}
        {bars}
      </BarChart>
    </ResponsiveContainer>
  )
}

PanelChart.propTypes = {
  kind: PropTypes.oneOf(['line', 'bar']).isRequired,
  overTime: PropTypes.bool.isRequired,
  money: PropTypes.bool.isRequired,
  series: PropTypes.arrayOf(PropTypes.string).isRequired,
  points: PropTypes.arrayOf(
    PropTypes.shape({
      label: PropTypes.string,
      at: PropTypes.number,
      values: PropTypes.arrayOf(PropTypes.number),
      shown: PropTypes.arrayOf(PropTypes.string),
    })
  ).isRequired,
}
