import PropTypes from 'prop-types'
import React from 'react'
import {
  Bar,
  BarChart,
  Cell,
  ResponsiveContainer,
  Tooltip,
  XAxis,
  YAxis,
} from 'recharts'
import { CustomTooltip } from './components'
import { USDollar, USDollarNoCents } from '../../common/money'
import { generateColor, useDarkMode, useNarrowScreen } from './utils'

export default function Merchants({ data }) {
  const isDark = useDarkMode()
  const isNarrow = useNarrowScreen()

  if (isNarrow) {
    const max = Math.max(...data.map(d => d.value), 1)
    return (
      <div className="flex flex-col gap-3 py-1">
        {data.map((c, i) => (
          <div key={c.name} className="min-w-0">
            <div className="flex items-baseline justify-between gap-2 text-sm mb-1">
              <span className="min-w-0 [overflow-wrap:anywhere] font-medium">
                {c.name}
              </span>
              <span className="shrink-0 muted tabular-nums">
                {USDollar.format(c.value)}
              </span>
            </div>
            <div className="w-full h-2.5 rounded bg-smoke dark:bg-dark overflow-hidden">
              <div
                className="h-full rounded"
                style={{
                  width: `${Math.max((c.value / max) * 100, 2)}%`,
                  backgroundColor: generateColor(i, data.length, isDark),
                }}
              />
            </div>
          </div>
        ))}
      </div>
    )
  }

  return (
    <ResponsiveContainer width="100%" height={420} style={{ marginLeft: -20 }}>
      <BarChart data={data}>
        <YAxis
          tickFormatter={n => {
            if (n >= 1000000) {
              return `$${(n / 1000000).toFixed(0)}M`
            }
            if (n >= 1000) {
              return `$${(n / 1000).toFixed(0)}K`
            }
            return USDollarNoCents.format(n)
          }}
          width={65}
          tickMargin={0}
        />
        {data.length > 8 ? (
          <XAxis
            dataKey="name"
            textAnchor="end"
            verticalAnchor="start"
            interval={0}
            height={80}
            angle={-45}
          />
        ) : (
          <XAxis
            dataKey="name"
            interval={0}
            tick={({ x, y, payload }) => (
              <g transform={`translate(${x},${y})`}>
                {payload.value.split(' ').map((line, index) => (
                  <text
                    key={index}
                    x={0}
                    y={index * 10}
                    dy={16}
                    textAnchor="middle"
                    fill="#666"
                    fontSize={12}
                  >
                    {line}
                  </text>
                ))}
              </g>
            )}
          />
        )}
        <Tooltip content={CustomTooltip} cursor={{ fill: 'transparent' }} />
        <Bar dataKey="value" radius={[5, 5, 0, 0]}>
          {data.map((c, i) => (
            <Cell
              key={c.name}
              style={{ outline: 'none' }}
              fill={generateColor(i, data.length, isDark)}
            />
          ))}
        </Bar>
      </BarChart>
    </ResponsiveContainer>
  )
}

Merchants.propTypes = {
  data: PropTypes.arrayOf(
    PropTypes.shape({
      name: PropTypes.string,
      value: PropTypes.number,
    })
  ).isRequired,
}
