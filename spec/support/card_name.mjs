// Runs the browser's copy of the card name rules for
// spec/models/user/card_name_spec.rb: names in on stdin, results out on stdout.
import { readFileSync } from 'node:fs'
import {
  MAX_LENGTH,
  automatic,
  normalize,
  problem,
} from '../../app/javascript/common/card_name.js'

const results = JSON.parse(readFileSync(0, 'utf8')).map(
  ({ full_name: fullName, preferred_name: preferredName }) => {
    const name = automatic({ fullName, preferredName })
    const custom = normalize(preferredName)

    return {
      name,
      problem: problem(name),
      custom,
      custom_problem: problem(custom),
    }
  }
)

process.stdout.write(JSON.stringify({ maxLength: MAX_LENGTH, results }))
