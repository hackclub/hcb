# frozen_string_literal: true

module BreakdownEngine
  TIMEFRAMES = {
    "Past year"  => 1.year,
    "Past month" => 1.month
  }.freeze
  MIN_ITEMS_PER_YEAR = 10

  def self.card_category_label(merchant_category)
    TransactionCategory::Definition::BY_STRIPE_MERCHANT_CATEGORY[merchant_category]&.label || "Uncategorized"
  end

  def self.date_range(timeframe)
    if TIMEFRAMES.key?(timeframe)
      [TIMEFRAMES[timeframe].ago, Time.current]
    elsif timeframe.to_s.match?(/\A\d{4}\z/) && timeframe.to_i.positive?
      year = Time.zone.local(timeframe.to_i)
      [year.beginning_of_year, year.end_of_year]
    else
      [nil, Time.current]
    end
  end

  def self.timeframes_for(event, years: true)
    rolling = TIMEFRAMES.select { |_, duration| event.created_at < duration.ago }.keys

    return ["All time", *rolling] unless years

    years = Rails.cache.fetch("breakdown_timeframe_years_#{event.id}", expires_in: 1.hour, race_condition_ttl: 1.minute) do
      Ledger::Query.new({}).execute(ledgers: [event.ledger]).unscope(:order)
                   .group(Arel.sql("EXTRACT(YEAR FROM ledger_items.datetime)"))
                   .having("COUNT(*) >= ?", MIN_ITEMS_PER_YEAR)
                   .count
                   .keys
                   .map { |year| year.to_i.to_s }
                   .sort
                   .reverse
    end

    ["All time", *rolling, *years]
  end

end
