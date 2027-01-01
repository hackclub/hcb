// At zero raised a new nonprofit still has setup costs. Beyond that,
// interpolate each scenario independently between adjacent budgets.
export function yearOneCosts(
  raised,
  { hcbPercent, sponsorPercent, setupEstimate, nonprofit }
) {
  const index = nonprofit.findIndex(point => point.raised >= raised)
  const upper = nonprofit[index]
  const lower = nonprofit[index - 1] ?? { raised: 0, ...setupEstimate }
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
