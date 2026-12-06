# frozen_string_literal: true

class Metric
  # Building blocks for metrics computed from ledger items instead of canonical
  # and raw transactions. A ledger item is one transaction as the ledger shows
  # it: it already knows its amount net of refunds and returns, its status, who
  # is behind it (author), and which organization or card grant it's on, so
  # most metrics come down to filtering and grouping one table.
  module LedgerItems
    extend ActiveSupport::Concern

    # Items where money moved, or is moving. This leaves out declined and
    # released card charges, items that were reversed (they net to zero), and
    # transfers that were canceled, rejected or failed.
    MOVED_STATUSES = %w[settled pending].freeze

    # Items a person spends money with. Transfers between organizations move
    # money rather than spend it, so they're left out.
    SPENDING_TYPES = %w[CardCharge AchTransfer Check IncreaseCheck].freeze

    # Card charges keep their merchant details on the Stripe authorization.
    MERCHANT_DATA = "raw_pending_stripe_transactions.stripe_transaction->'merchant_data'"

    MERCHANT_NAME = <<~SQL.squish
      CASE
        WHEN #{MERCHANT_DATA}->>'name' SIMILAR TO '(SQ|GOOGLE|TST|RAZ|INF|PayUp|IN|INT|\\*)%'
          THEN TRIM(UPPER(#{MERCHANT_DATA}->>'name'))
        ELSE TRIM(UPPER(SPLIT_PART(#{MERCHANT_DATA}->>'name', '*', 1)))
      END
    SQL

    LOCATION = <<~SQL.squish
      TRIM(UPPER(CONCAT_WS(' - ',
        COALESCE(#{MERCHANT_DATA}->>'country', ''),
        NULLIF(#{MERCHANT_DATA}->>'state', ''),
        COALESCE(#{MERCHANT_DATA}->>'postal_code', '')
      )))
    SQL

    CATEGORY = "UPPER(card_charges.merchant_category)"

    AMOUNT_SPENT = "SUM(ledger_items.amount_cents) * -1"

    private

    def items_this_year
      ::Ledger::Item.where(status: MOVED_STATUSES, datetime: Time.utc(Metric.year)...Time.utc(Metric.year + 1))
    end

    # Items on the organization's ledger or one of its card grants' ledgers.
    # Issuing a card grant moves money from one to the other, which is neither
    # spending nor raising, so those transfers are left out.
    def organization_items(event)
      # Look the ledgers up first: an organization has a handful, but Postgres
      # can't tell that from a subquery and scans every item instead.
      ledger_ids = ::Ledger.where(event_id: event.id).pluck(:id) + ::Ledger.where(card_grant_id: event.card_grants.select(:id)).pluck(:id)

      without_card_grant_transfers(on_ledgers(items_this_year, ledger_ids))
    end

    def without_card_grant_transfers(items)
      items.where("ledger_items.special_appearance IS DISTINCT FROM 'card_grant'")
    end

    # Items on organizations' ledgers (or their card grants'), leaving out
    # organizations whose plan keeps them out of HCB's public stats (Hack
    # Club's own accounts, for example). Items that aren't on any
    # organization's ledger yet are left out too.
    def included_in_stats(items)
      omitted_events = ::Event.joins(:plan).where(event_plans: { type: ::Event::Plan.that(:omit_stats).map(&:name) }).select(:id)
      omitted_ledgers = ::Ledger.where(event_id: omitted_events).or(::Ledger.where(card_grant_id: ::CardGrant.where(event_id: omitted_events).select(:id)))

      on_ledgers(items, ::Ledger.where.not(id: omitted_ledgers.select(:id)))
    end

    def on_ledgers(items, ledgers)
      ledgers = ledgers.select(:id) if ledgers.is_a?(ActiveRecord::Relation)
      items.where(id: ::Ledger::Mapping.where(on_primary_ledger: true, ledger_id: ledgers).select(:ledger_item_id))
    end

    # Card charges, joined to the authorization that holds the merchant's name,
    # location and category.
    def card_charges(items)
      items.where(linked_object_type: "CardCharge")
           .joins("JOIN card_charges ON card_charges.id = ledger_items.linked_object_id")
           .joins("LEFT JOIN raw_pending_stripe_transactions ON raw_pending_stripe_transactions.id = card_charges.raw_pending_stripe_transaction_id")
    end

    def spending_by(items, expression)
      items.group(Arel.sql(expression))
           .order(Arel.sql("#{AMOUNT_SPENT} DESC"))
           .pluck(Arel.sql(expression), Arel.sql(AMOUNT_SPENT))
    end

    # By the name on the card statement, without looking merchants up.
    def spending_by_statement_name(items)
      spending_by(card_charges(items), MERCHANT_NAME).to_h
    end

    def spending_by_category(items)
      spending_by(card_charges(items), CATEGORY).to_h
    end

    def spending_by_location(items, limit: nil)
      rows = card_charges(items).group(Arel.sql(LOCATION)).order(Arel.sql("#{AMOUNT_SPENT} DESC")).limit(limit)
                                .pluck(Arel.sql(LOCATION), Arel.sql(AMOUNT_SPENT))
                                .map { |location, amount_spent| { location:, amount_spent: } }

      sum_by_geocoded_location(rows)
    end

    # Names merchants through YellowPages where it knows the merchant, and
    # falls back to the name on the card statement.
    def spending_by_merchant(items, minimum_charges: nil)
      card_charges(items).group(Arel.sql("card_charges.merchant_network_id"), Arel.sql(MERCHANT_NAME))
                         .then { |rows| minimum_charges ? rows.having("COUNT(*) >= ?", minimum_charges) : rows }
                         .order(Arel.sql("#{AMOUNT_SPENT} DESC"))
                         .pluck(Arel.sql("card_charges.merchant_network_id"), Arel.sql(MERCHANT_NAME), Arel.sql(AMOUNT_SPENT))
                         .each_with_object(Hash.new(0)) do |(network_id, statement_name, amount_spent), totals|
                           name = YellowPages::Merchant.lookup(network_id:).name || statement_name
                           totals[name] += amount_spent
                         end
                         .to_h
    end

    def net_by_date(items)
      items.group(Arel.sql("DATE(ledger_items.datetime)"))
           .order(Arel.sql("DATE(ledger_items.datetime)"))
           .sum(:amount_cents)
    end

  end

end
