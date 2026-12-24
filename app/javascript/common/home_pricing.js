// The first segment runs from zero to the smallest preset. Beyond that,
// interpolate each scenario independently between adjacent budgets.
export function yearOneCosts(
  raised,
  { hcbPercent, sponsorPercent, nonprofit }
) {
  const index = nonprofit.findIndex(point => point.raised >= raised)
  const upper = nonprofit[index]
  const lower = nonprofit[index - 1] ?? { raised: 0, lean: 0, funderReady: 0 }
  const fraction = (raised - lower.raised) / (upper.raised - lower.raised)
  const interpolate = key =>
    Math.round(lower[key] + fraction * (upper[key] - lower[key]))
  const percent = rate => Math.round((raised * rate) / 100)

  return {
    hcb: [percent(hcbPercent)],
    sponsor: sponsorPercent.map(percent),
    nonprofit: [interpolate('lean'), interpolate('funderReady')],
  }
}
