# frozen_string_literal: true

# == Schema Information
#
# Table name: ledgers
#
#  id              :bigint           not null, primary key
#  primary         :boolean          not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  card_grant_id   :bigint
#  event_id        :bigint
#  legal_entity_id :bigint
#
# Indexes
#
#  index_ledgers_on_card_grant_id     (card_grant_id)
#  index_ledgers_on_event_id          (event_id)
#  index_ledgers_on_id_and_primary    (id,primary) UNIQUE
#  index_ledgers_on_legal_entity_id   (legal_entity_id)
#  index_ledgers_unique_card_grant    (card_grant_id) UNIQUE WHERE (card_grant_id IS NOT NULL)
#  index_ledgers_unique_event         (event_id) UNIQUE WHERE (event_id IS NOT NULL)
#  index_ledgers_unique_legal_entity  (legal_entity_id) UNIQUE WHERE (legal_entity_id IS NOT NULL)
#
# Foreign Keys
#
#  fk_rails_...  (card_grant_id => card_grants.id)
#  fk_rails_...  (event_id => events.id)
#  fk_rails_...  (legal_entity_id => legal_entities.id)
#
# Check Constraints
#
#  ledgers_owner_rules_v2  ("primary" IS TRUE AND num_nonnulls(event_id, card_grant_id, legal_entity_id) = 1 OR "primary" IS FALSE AND num_nonnulls(event_id, card_grant_id, legal_entity_id) = 0)
#
class Ledger < ApplicationRecord
  self.table_name = "ledgers"

  include Hashid::Rails
  prepend MemoWise
  has_paper_trail

  # Possible owners for a primary ledger
  belongs_to :event, optional: true
  belongs_to :card_grant, optional: true
  belongs_to :legal_entity, optional: true
  validate :validate_owner_based_on_primary

  has_many :mappings, class_name: "Ledger::Mapping"
  has_many :pinned_mappings, -> { pinned }, class_name: "Ledger::Mapping", inverse_of: :ledger
  has_many :items, through: :mappings, source: :ledger_item, class_name: "Ledger::Item"
  has_many :pinned_items, through: :pinned_mappings, source: :ledger_item, class_name: "Ledger::Item"

  has_many :canonical_transactions, through: :items
  has_many :canonical_pending_transactions, through: :items

  monetize def balance_cents(start_date: nil, end_date: nil)
    query_items(start_date:, end_date:).sum(:amount_cents)
  end

  # The balance at the end of each day that had activity, keyed by date, from
  # the same items balance_cents sums: the last entry is the current balance.
  # One query: each day's items are summed, then the days are accumulated.
  def balance_by_date
    daily = query_items.unscope(:order, :preload)
                       .group(Arel.sql("DATE(ledger_items.datetime)"))
                       .select(Arel.sql("DATE(ledger_items.datetime) AS date, SUM(ledger_items.amount_cents) AS amount_cents"))

    Ledger::Item.unscoped.from(daily, :daily)
                .order(Arel.sql("daily.date"))
                .pluck(Arel.sql("daily.date"), Arel.sql("SUM(daily.amount_cents) OVER (ORDER BY daily.date)"))
                .to_h { |date, balance_cents| [date, balance_cents.to_i] }
  end

  # Repayments pay an expense back, so they come off expenses rather than
  # counting as revenue, the same way Event::StatementOfActivity does it.
  monetize def revenue_cents(start_date: nil, end_date: nil)
    query_items(start_date:, end_date:, amount: { "$gt": 0 }).sum(:amount_cents) - repayments_received_cents(start_date:, end_date:)
  end

  # Money in that paid an expense back (see Repayment.received_ledger_items).
  # Memoized per date range, since both revenue_cents and expenses_cents take
  # it off their totals.
  monetize memo_wise def repayments_received_cents(start_date: nil, end_date: nil)
    query_items(start_date:, end_date:, amount: { "$gt": 0 }).where(id: Repayment.received_ledger_items.select(:id)).sum(:amount_cents)
  end

  # The fiscal sponsorship fee accrues as revenue arrives but only lands on the
  # ledger once it's charged, so the fee that's still pending is an expense
  # that hasn't happened yet — the same amount the ledger renders as a pending
  # "Fiscal sponsorship" row, and the same amount available_balance_cents holds
  # back, which keeps revenue - expenses == available balance. A negative fee
  # balance is a fee credit, not an expense, hence the floor at zero.
  # Repayments received come off expenses, mirroring revenue_cents.
  monetize def expenses_cents = query_items(amount: { "$lt": 0 }).sum(:amount_cents).abs - repayments_received_cents + [fronted_fee_balance_cents, 0].max

  # A negative fee balance is a fee credit. Credits are not spendable, so
  # they never add to the available balance.
  monetize def available_balance_cents = balance_cents - [fronted_fee_balance_cents, 0].max

  def receipt_required?
    event&.plan&.receipt_required? || card_grant&.event&.plan&.receipt_required?
  end

  def fronted_fee_balance_cents
    return 0 if event.nil?

    @fronted_fee_balance_cents ||=
      begin
        feed_fronted_pts = canonical_pending_transactions
                           .incoming
                           .fronted
                           .not_waived
                           .not_declined

        feed_fronted_balance = sum_fronted_amount(feed_fronted_pts)

        (event.fees.sum(:amount_cents_as_decimal) - total_fee_payments_cents + (feed_fronted_balance * BigDecimal(event.revenue_fee))).ceil
      end
  end

  def fee_balance_cents
    return 0 if event.nil?

    event.fees.sum(:amount_cents_as_decimal).ceil - total_fee_payments_cents
  end

  def total_fee_payments_cents
    return 0 if event.nil?

    @total_fee_payments_cents ||=
      begin
        paid = canonical_transactions.includes(:fee).where(fee: { reason: "HACK CLUB FEE" }).sum(:amount_cents)
        in_transit = canonical_pending_transactions.bank_fee.unsettled.sum(:amount_cents)

        (paid + in_transit) * -1
      end
  end

  def sum_fronted_amount(pts)
    pt_sum_by_ledger_item = pts.group(:ledger_item_id).sum(:amount_cents)
    ledger_items = pt_sum_by_ledger_item.keys

    ct_sum_by_ledger_item = canonical_transactions.where(ledger_item_id: ledger_items)
                                                  .group(:ledger_item_id)
                                                  .sum(:amount_cents)

    pt_sum_by_ledger_item.reduce 0 do |sum, (ledger_item, pt_sum)|
      sum + [pt_sum - (ct_sum_by_ledger_item[ledger_item] || 0), 0].max
    end
  end

  # Batch versions of the balances above, for many ledgers in a fixed number of
  # queries, keyed by ledger id. Keep them in sync with the instance methods.
  # Event ledgers need their event's plan loaded (for revenue_fee).

  def self.balance_cents_by_id(ledgers)
    Ledger::Mapping.joins(:ledger_item)
                   .where(ledger: ledgers)
                   .where.not(ledger_items: { ct_count: 0, cpt_count: 0 })
                   .group(:ledger_id)
                   .sum("ledger_items.amount_cents")
  end

  def self.fronted_fee_balance_cents_by_id(ledgers)
    ledgers = ledgers.select(&:event_id)
    ids = ledgers.map(&:id)

    fees = Fee.where(event_id: ledgers.map(&:event_id)).group(:event_id).sum(:amount_cents_as_decimal)
    paid = by_ledger(CanonicalTransaction.joins(:fee).where(fees: { reason: "HACK CLUB FEE" }), ids).sum(:amount_cents)
    in_transit = by_ledger(CanonicalPendingTransaction.bank_fee.unsettled, ids).sum(:amount_cents)
    fronted = sum_fronted_amount_by_id(by_ledger(CanonicalPendingTransaction.incoming.fronted.not_waived.not_declined, ids), ids)

    ledgers.to_h do |ledger|
      total_fee_payments_cents = -(paid.fetch(ledger.id, 0) + in_transit.fetch(ledger.id, 0))
      feed_fronted_balance = fronted.fetch(ledger.id, 0)

      [ledger.id, (fees.fetch(ledger.event_id, 0) - total_fee_payments_cents + (feed_fronted_balance * BigDecimal(ledger.event.revenue_fee))).ceil]
    end
  end

  def self.available_balance_cents_by_id(ledgers)
    balances = balance_cents_by_id(ledgers)
    fronted_fee_balances = fronted_fee_balance_cents_by_id(ledgers)

    ledgers.to_h { |ledger| [ledger.id, balances.fetch(ledger.id, 0) - [fronted_fee_balances.fetch(ledger.id, 0), 0].max] }
  end

  def self.sum_fronted_amount_by_id(pts, ids)
    pt_sums = pts.group(:ledger_item_id).sum(:amount_cents)
    ct_sums = by_ledger(CanonicalTransaction.where(ledger_item_id: pt_sums.keys.map(&:last)), ids).group(:ledger_item_id).sum(:amount_cents)

    pt_sums.each_with_object(Hash.new(0)) do |((ledger_id, ledger_item_id), pt_sum), sums|
      sums[ledger_id] += [pt_sum - ct_sums.fetch([ledger_id, ledger_item_id], 0), 0].max
    end
  end

  # Canonical (pending) transactions on the given ledgers, grouped by ledger.
  def self.by_ledger(transactions, ids)
    transactions.joins(ledger_item: :ledger_mappings)
                .where(ledger_mappings: { ledger_id: ids })
                .group("ledger_mappings.ledger_id")
  end

  private_class_method :sum_fronted_amount_by_id, :by_ledger

  private

  # Every total goes through Ledger::Query so they all count the same set of
  # items as the balance does.
  def query_items(start_date: nil, end_date: nil, amount: nil, also: nil)
    Ledger::Query.new({
                        "$and": [
                          ({ datetime: { "$gte": start_date } } if start_date),
                          ({ datetime: { "$lte": end_date } } if end_date),
                          ({ amount_cents: amount } if amount),
                          also
                        ].compact
                      }).execute(ledgers: [self])
  end

  def owner_ids
    [event_id, card_grant_id, legal_entity_id].compact
  end

  def validate_owner_based_on_primary
    if primary?
      # Primary ledger must have exactly one owner
      if owner_ids.none?
        errors.add(:base, "Primary ledger must have an owner (event, card grant, or legal entity)")
      end

      if owner_ids.many?
        errors.add(:base, "Primary ledger cannot have more than one owner")
      end
    else
      # Non-primary ledger must not have any owners
      if owner_ids.any?
        errors.add(:base, "Non-primary ledger cannot have an owner")
      end
    end
  end

end
