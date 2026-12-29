# frozen_string_literal: true

module BreakdownEngine
  TIMEFRAMES = {
    "Past year"  => 1.year,
    "Past month" => 1.month
  }.freeze
  MIN_ITEMS_PER_YEAR = 10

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

  # The organization's ledger items in a timeframe, matched by the same
  # Ledger::Query the ledger page runs. Unordered, since every caller aggregates.
  #
  # Only its own ledger by default: funding a card grant is already spending
  # there, so what the grant was then spent on would count that money twice.
  # include_card_grants adds its card grants' ledgers.
  def self.ledger_items(event, start_date: nil, end_date: nil, conditions: [], include_card_grants: false)
    ledgers = [event.ledger]
    ledgers += Ledger.where(card_grant: event.card_grants) if include_card_grants

    Ledger::Query.new({
                        "$and": [
                          ({ datetime: { "$gte": start_date.to_date } } if start_date.present?),
                          ({ datetime: { "$lt": end_date.to_date.next_day } } if end_date.present?),
                          *conditions
                        ].compact
                      }).execute(ledgers:).unscope(:order)
  end

  # Card spending: pending and settled card charges, joined to their charge
  # for its merchant. Refunds are card charges too, so sums net them out.
  # statuses: nil takes every card charge item, declined ones included.
  def self.card_charge_items(event, start_date: nil, end_date: nil, statuses: %w[pending settled], include_card_grants: false)
    ledger_items(event, start_date:, end_date:, include_card_grants:, conditions: [
      { linked_object_type: "CardCharge" },
      ({ status: { "$in": statuses } } if statuses)
    ].compact).joins("INNER JOIN card_charges ON card_charges.id = ledger_items.linked_object_id")
  end

end
