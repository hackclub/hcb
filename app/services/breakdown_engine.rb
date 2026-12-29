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

  # The organization's ledger items in a timeframe, across its own ledger and
  # its card grants' ledgers, matched by the same Ledger::Query the ledger page
  # runs. Unordered, since every caller aggregates.
  def self.ledger_items(event, start_date: nil, end_date: nil, conditions: [])
    ledgers = [event.ledger, *Ledger.where(card_grant: event.card_grants)]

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
  #
  # owner is an organization (its own and its card grants' charges) or a user
  # (the charges on cards in their name, across every organization and grant).
  def self.card_charge_items(owner, start_date: nil, end_date: nil, statuses: %w[pending settled])
    return cardholder_card_charge_items(owner, start_date:, end_date:, statuses:) if owner.is_a?(User)

    ledger_items(owner, start_date:, end_date:, conditions: [
      { linked_object_type: "CardCharge" },
      ({ status: { "$in": statuses } } if statuses)
    ].compact).joins("INNER JOIN card_charges ON card_charges.id = ledger_items.linked_object_id")
  end

  # The same timeframe and status bounds as an organization's, over the
  # charges on a user's own cards. Ledger::Item.card_charges already joins
  # card_charges, and each charge's primary ledger (ledgers, card_grants).
  def self.cardholder_card_charge_items(user, start_date: nil, end_date: nil, statuses: %w[pending settled])
    items = Ledger::Item.card_charges_for_cardholder(user.id)
    items = items.where(ledger_items: { datetime: start_date.to_date.beginning_of_day.. }) if start_date.present?
    items = items.where(ledger_items: { datetime: ...end_date.to_date.next_day.beginning_of_day }) if end_date.present?
    items = items.where(ledger_items: { status: statuses }) if statuses
    items
  end

end
