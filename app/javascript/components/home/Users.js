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
import { USDollarNoCents } from '../../common/money'
import { generateColor, useDarkMode } from './utils'

export default function Users({ data }) {
  const isDark = useDarkMode()
  const longestName = Math.max(...data.map(d => (d.name || '').length), 0)
  const yAxisWidth = Math.min(
    140,
    Math.max(75, Math.ceil(longestName * 7.5 + 14))
  )

  return (
    <ResponsiveContainer width="100%" height={420}>
      <BarChart data={data} layout="vertical" margin={{ left: 4, right: 12 }}>
        <XAxis
          type="number"
          tickFormatter={n => {
            if (n >= 1000000) {
              return `$${(n / 1000000).toFixed(0)}M`
            }
            if (n >= 1000) {
              return `$${(n / 1000).toFixed(0)}K`
            }
            return USDollarNoCents.format(n)
          }}
        />
        <YAxis
          type="category"
          dataKey="name"
          width={yAxisWidth}
          interval={0}
          tick={{ fontSize: 12 }}
        />
        <Tooltip content={CustomTooltip} cursor={{ fill: 'transparent' }} />
        <Bar dataKey="value" radius={[0, 5, 5, 0]}>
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

Users.propTypes = {
  data: PropTypes.arrayOf(
    PropTypes.shape({
      name: PropTypes.string,
      value: PropTypes.number,
    })
  ).isRequired,
}
