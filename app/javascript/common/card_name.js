// Works out the name that gets printed on someone's cards, so forms can preview
// it as it's typed. This is a line-by-line port of
// app/models/user/card_name.rb, which decides the name that's really used.
// Change them together: spec/models/user/card_name_spec.rb runs both and fails
// if they ever disagree.

export const MAX_LENGTH = 24

const SPACES =
  /[\t-\r \u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000]+/gu
const APOSTROPHES = /[\u2018\u2019\u02bc]/gu
const LETTER = /\p{L}/u
const LATIN = /\p{Script=Latin}/u
const NON_LATIN_LETTER = /(?!\p{Script=Latin})\p{L}/u
const UNSUPPORTED_CHARACTER = /[^\p{Script=Latin}.,'\- ]/u

const HONORIFICS = ['mr', 'mrs', 'ms', 'miss', 'mx', 'dr', 'prof', 'rev']
const SUFFIXES = ['jr', 'sr', 'ii', 'iii', 'iv']

// Ruby counts code points; JavaScript's `length` counts UTF-16 units.
const lengthOf = name => [...name].length

export function normalize(name) {
  return (name ?? '')
    .normalize('NFC')
    .replace(APOSTROPHES, "'")
    .replace(SPACES, ' ')
    .replace(/^ | $/g, '')
}

export function automatic({ preferredName, fullName }) {
  const preferred = normalize(preferredName)

  return shorten(preferred === '' ? normalize(fullName) : preferred)
}

// Why a normalized name can't be printed, or null if it can.
export function problem(name) {
  if (name === '') return 'blank'
  if (lengthOf(name) > MAX_LENGTH) return 'too_long'
  if (NON_LATIN_LETTER.test(name)) return 'non_latin'
  if (UNSUPPORTED_CHARACTER.test(name) || !LATIN.test(name)) return 'characters'

  return null
}

function shorten(name) {
  if (lengthOf(name) <= MAX_LENGTH) return name

  const words = significantWords(name)
  if (words.length === 0) return truncate(name, MAX_LENGTH)

  let short = words.join(' ')
  if (lengthOf(short) <= MAX_LENGTH) return short
  if (words.length === 1) return truncate(short, MAX_LENGTH)

  const first = words[0]
  const last = words[words.length - 1]
  short = `${first} ${last}`
  if (lengthOf(short) <= MAX_LENGTH) return short

  return `${truncate(first, MAX_LENGTH - 2)} ${last.match(LETTER)[0]}`
}

function significantWords(name) {
  let words = name.split(' ')
  while (words.length > 1 && isTitle(words[0], HONORIFICS)) {
    words = words.slice(1)
  }
  while (words.length > 1 && isTitle(words[words.length - 1], SUFFIXES)) {
    words = words.slice(0, -1)
  }

  // "Hackworth, Fiona" is Fiona Hackworth
  let parts = words
    .join(' ')
    .split(',')
    .map(normalize)
    .filter(part => part !== '')
  if (parts.length === 2) parts = parts.reverse()

  return parts
    .join(' ')
    .split(' ')
    .filter(word => LETTER.test(word))
}

function isTitle(word, titles) {
  return titles.includes(word.replace(/[.,]/g, '').toLowerCase())
}

function truncate(name, length) {
  return normalize([...name].slice(0, length).join(''))
}
