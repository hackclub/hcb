import assert from 'node:assert/strict'
import test from 'node:test'
import pricing from '../../config/home_pricing.json' with { type: 'json' }
import { yearOneCosts } from '../../app/javascript/common/home_pricing.js'

for (const [raised, lean, funderReady, hcb] of [
  [0, 1000, 6000, 0],
  [25000, 2150, 8750, 1750],
  [50000, 3300, 11500, 3500],
  [100000, 10600, 15600, 7000],
  [175000, 12550, 28100, 12250],
  [250000, 14500, 40600, 17500],
  [500000, 25100, 66800, 35000],
  [1000000, 50800, 102500, 70000],
]) {
  test(`year-one costs for $${raised} raised`, () => {
    assert.deepEqual(yearOneCosts(raised, pricing), {
      hcb: [hcb],
      sponsor: [raised * 0.08, raised * 0.15],
      nonprofit: [lean, funderReady],
    })
  })
}
