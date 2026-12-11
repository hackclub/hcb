# frozen_string_literal: true

# Live, cached headline figures shared by the public marketing pages (the HCB landing
# page and /for/funders).
module MarketingStats
  extend ActiveSupport::Concern

  FUNDER_STATS_CACHE_KEY = "marketing/funder_stats"

  private

  # Headline figures, computed live and cached so the page never runs heavy aggregates inline.
  #
  # TODO(stats): confirm the exact scopes/formatting with the team before launch, and
  # wire `countries` to a real source (currently a placeholder).
  def funder_stats
    Rails.cache.fetch(FUNDER_STATS_CACHE_KEY, expires_in: 12.hours) do
      {
        moved: humanized_money(CanonicalTransaction.included_in_stats.sum("ABS(amount_cents)")),
        organizations: humanized_count(Event.not_omitted.not_hidden.not_demo_mode.approved.count),
        countries: "40+", # TODO(stats): compute from a real country source
        founded: "2018",
      }
    end
  end

  # Floors to a round figure so the trailing "+" is always truthful (e.g. "$143M+").
  def humanized_money(cents)
    dollars = cents.to_i / 100

    if dollars >= 1_000_000_000
      "$#{(dollars / 100_000_000) / 10.0}B+"
    elsif dollars >= 1_000_000
      "$#{dollars / 1_000_000}M+"
    elsif dollars >= 1_000
      "$#{dollars / 1_000}K+"
    else
      "$#{dollars}"
    end
  end

  # Floors a count to two significant figures (e.g. 5_234 -> "5,200+").
  def humanized_count(count)
    return count.to_s if count < 1_000

    unit = 10**(Math.log10(count).floor - 1)
    floored = (count / unit) * unit
    "#{ActiveSupport::NumberHelper.number_to_delimited(floored)}+"
  end
end
