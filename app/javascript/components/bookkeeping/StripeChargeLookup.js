import PropTypes from 'prop-types'
import React, { useState } from 'react'

const StripeChargeLookup = ({ redesign = false }) => {
  const [search, setSearch] = useState('')
  const [results, setResults] = useState({})

  const handleChange = async event => {
    console.log('change occurred')
    const searchTerm = (event.target.value || '').trim()
    await setSearch(searchTerm)

    if (searchTerm == '') {
      return
    }
    console.log(results[searchTerm])
    if (results[searchTerm] || results[searchTerm] == 'loading...') {
      return
    }
    console.log('marking as loading')

    const loadingResults = { ...results }
    loadingResults[searchTerm] = 'loading...'
    await setResults(loadingResults)

    fetch(`/stripe_charge_lookup?id=${searchTerm}`)
      .then(d => (d.status === 404 ? 'not found!' : d.json()))
      .then(data => {
        const modifiedResults = { ...results }
        modifiedResults[searchTerm] = data
        setResults({ ...modifiedResults })
      })
      .catch(err => {
        const errorResults = { ...results }
        errorResults[searchTerm] = 'lookup failed!'
        setResults(errorResults)
        console.log(err)
      })
  }

  const result = JSON.stringify(results[search], null, 2)

  if (redesign) {
    return (
      <div className="flex flex-col gap-3.5">
        <div className="field">
          <label htmlFor="stripe_charge_lookup_id">Stripe charge ID</label>
          <input
            id="stripe_charge_lookup_id"
            type="text"
            placeholder="ch_1234"
            onChange={handleChange}
            value={search}
          />
        </div>

        <pre className="m-0 min-h-12 overflow-x-auto">
          <code>{result}</code>
        </pre>
      </div>
    )
  }

  return (
    <>
      <input
        type="text"
        onChange={handleChange}
        value={search}
        style={{ display: 'block' }}
      />

      <code
        style={{
          display: 'block',
          width: 'fit-content',
          minWidth: '25vw',
          minHeight: '3rem',
        }}
      >
        <pre>{result}</pre>
      </code>
    </>
  )
}

StripeChargeLookup.propTypes = {
  redesign: PropTypes.bool,
}

export default StripeChargeLookup
