# frozen_string_literal: true

# Paying back one expense, in full or in part, funded either by one
# disbursement (another organization pays the expense back) or by money that
# came in on the same ledger and was marked as paying it back (e.g. a check
# from whoever owed it). An expense can be repaid by several repayments, as
# long as together they don't repay more than it cost.
# == Schema Information
#
# Table name: repayments
#
#  id                      :bigint           not null, primary key
#  amount_cents            :integer          not null
#  previous_categories     :jsonb            not null
#  created_at              :datetime         not null
#  updated_at              :datetime         not null
#  created_by_id           :bigint
#  disbursement_id         :bigint
#  ledger_item_id          :bigint           not null
#  repaying_ledger_item_id :bigint
#
# Indexes
#
#  index_repayments_on_created_by_id            (created_by_id)
#  index_repayments_on_disbursement_id          (disbursement_id) UNIQUE
#  index_repayments_on_ledger_item_id           (ledger_item_id)
#  index_repayments_on_repaying_ledger_item_id  (repaying_ledger_item_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (created_by_id => users.id)
#  fk_rails_...  (disbursement_id => disbursements.id)
#  fk_rails_...  (ledger_item_id => ledger_items.id)
#  fk_rails_...  (repaying_ledger_item_id => ledger_items.id)
#
# Check Constraints
#
#  repayments_disbursement_or_repaying_ledger_item  (num_nonnulls(disbursement_id, repaying_ledger_item_id) = 1)
#  repayments_positive_amount                       (amount_cents > 0)
#
class Repayment < ApplicationRecord
  # Both sides on the recipient's ledger reduce expenses instead of counting
  # the incoming repayment as revenue.
  CATEGORY_SLUG = "repayment"

  # Besides bank deposits with no linked object, the money in that could be
  # someone paying an expense back. Everything else is revenue, a refund or a
  # fee credit. Incoming transfers are allowed separately by
  # repaying_ledger_items.
  REPAYING_LINKED_OBJECT_TYPES = ["CheckDeposit"].freeze

  has_paper_trail

  belongs_to :disbursement, optional: true, inverse_of: :repayment
  belongs_to :repaying_ledger_item, class_name: "Ledger::Item", optional: true, inverse_of: :repaying_repayment
  belongs_to :created_by, class_name: "User", optional: true
  belongs_to :repaid_ledger_item, class_name: "Ledger::Item", foreign_key: :ledger_item_id, inverse_of: :repayments

  # Rejected and errored disbursements never moved money, so they don't count.
  # Repayments by a ledger item have no disbursement to fail.
  scope :not_failed, -> { left_joins(:disbursement).where("disbursements.id IS NULL OR disbursements.aasm_state NOT IN (?)", ["rejected", "errored"]) }

  validates :disbursement_id, uniqueness: true, allow_nil: true
  validates :repaying_ledger_item, uniqueness: { message: "has already been marked as a repayment" }, allow_nil: true
  validates :amount_cents, numericality: { only_integer: true, greater_than: 0 }
  validate :funded_by_a_disbursement_or_a_ledger_item
  validate :disbursement_is_a_repayment
  # Ledger item amounts can change later (e.g. a pending charge settling for
  # more), so these are only checked when the repayment is made. Whoever makes
  # one locks the repaid ledger item first, so two repayments made at once
  # can't both fit in what's left.
  validate :repaid_transaction_is_an_expense_of_the_event, on: :create
  validate :repays_at_most_what_is_unrepaid, on: :create
  validate :repaying_transaction_is_money_in_on_the_same_ledger, on: :create, if: :repaying_ledger_item
  validate :matches_repaying_amount, on: :create, if: :repaying_ledger_item

  # Pending and settled expenses on the organization's ledger. Transfers
  # between organizations can't be repaid, nor can account-verification
  # micro-deposits, whose amounts are redacted from transparent ledgers.
  def self.repayable_ledger_items(event)
    event.ledger.items
         .where(status: [:pending, :settled])
         .where("ledger_items.amount_cents < 0")
         .where("ledger_items.linked_object_type IS NULL OR ledger_items.linked_object_type NOT IN (?)", ["Disbursement::Outgoing", "Disbursement::Incoming"])
         .not_likely_account_verification_related
  end

  # SQL for how much of a ledger item's cost live repayments haven't covered.
  # An expense that settles for less than was repaid has nothing left, not a
  # negative amount; one that settles for more has the difference left.
  def self.unrepaid_cents_expression
    items = Ledger::Item.arel_table
    repaid = not_failed
             .where(arel_table[:ledger_item_id].eq(items[:id]))
             .select(Arel::Nodes::NamedFunction.new("COALESCE", [arel_table[:amount_cents].sum, Arel::Nodes.build_quoted(0)]))
    cost = Arel::Nodes::UnaryOperation.new("-", items[:amount_cents])

    Arel::Nodes::NamedFunction.new("GREATEST", [Arel::Nodes::Subtraction.new(cost, repaid.arel), Arel::Nodes.build_quoted(0)])
  end

  # Repayable items with some of their cost not yet repaid.
  def self.unrepaid_ledger_items(event)
    repayable_ledger_items(event).where(unrepaid_cents_expression.gt(0))
  end

  # Settled money in on the organization's ledger that could have paid an
  # expense back. Pending money in can still change amount or never arrive.
  #
  # Given a user, only what they may link is returned:
  # - Money in that isn't a transfer, for members of the organization.
  # - A plain transfer or payment from another organization that should have
  #   been sent as a repayment, for managers of the sender who can browse this ledger,
  #   which is what sending it as a repayment would have taken. Linking it
  #   moves the expense onto the sender's books, so nobody else can: the
  #   income would leave revenue here without the sender taking the expense.
  # Without a user, nothing is.
  #
  # A ledger item reads as settled once its money is fronted or its transfer
  # is approved, and either can still fall through with nothing to undo the
  # link. So the money must have actually arrived: a settled transaction,
  # and for a transfer, one that has been deposited.
  def self.repaying_ledger_items(event, user = nil)
    transfers = Disbursement.where(transfer_type: [nil, "transfer", "payment"], source_subledger_id: nil, destination_subledger_id: nil, aasm_state: "deposited")
                            .where.not(source_event_id: event.id)
    if user.nil? || !DisbursementPolicy.new(user, Disbursement.new(destination_event: event)).repay?
      transfers = transfers.none
    elsif !user.admin?
      transfers = transfers.where(source_event_id: user.manageable_events.select(:id))
    end
    member = user.present? && OrganizerPosition.role_at_least?(user, event, :member)

    event.ledger.items
         .where(status: :settled)
         .where("ledger_items.amount_cents > 0")
         .where("EXISTS (SELECT 1 FROM canonical_transactions WHERE canonical_transactions.ledger_item_id = ledger_items.id)")
         .where(
           "(? AND (ledger_items.linked_object_type IS NULL OR ledger_items.linked_object_type IN (?))) OR (ledger_items.linked_object_type = 'Disbursement::Incoming' AND ledger_items.linked_object_id IN (?))",
           member, REPAYING_LINKED_OBJECT_TYPES, transfers.select(:id)
         )
         .not_likely_account_verification_related
  end

  # An outgoing transfer is linked through its incoming side, the money in on
  # the recipient's ledger. Nil until the transfer has been sent.
  def self.markable_item(ledger_item)
    return ledger_item unless ledger_item.linked_object_type == "Disbursement::Outgoing"

    ledger_item.linked_object.disbursement.incoming_disbursement.ledger_item
  end

  # Money in that hasn't already been marked as repaying something.
  def self.unused_repaying_ledger_items(event, user = nil)
    repaying_ledger_items(event, user).where.not(id: where.not(repaying_ledger_item_id: nil).select(:repaying_ledger_item_id))
  end

  # What a ledger item could be marked as a repayment with: for an unrepaid
  # expense, unused money in of no more than what's left to repay; for unused
  # money in, unrepaid expenses with at least that much left to repay, limited
  # to what the user may link. The money in repays that much of the expense.
  #
  # The expense must be settled: a pending one can still be released or
  # canceled, and nothing would undo the link.
  def self.match_candidates(ledger_item, user = nil)
    event = ledger_item.primary_ledger&.event
    return Ledger::Item.none if event.nil?

    expenses = unrepaid_ledger_items(event).where(status: :settled)
    if ledger_item.amount_cents.negative?
      return Ledger::Item.none unless expenses.exists?(ledger_item.id)

      unused_repaying_ledger_items(event, user).where(amount_cents: ..ledger_item.unrepaid_cents)
    else
      return Ledger::Item.none unless unused_repaying_ledger_items(event, user).exists?(ledger_item.id)

      expenses.where(unrepaid_cents_expression.gteq(ledger_item.amount_cents))
    end
  end

  # The organization whose expenses were repaid.
  def event
    disbursement&.destination_event || repaying_ledger_item&.primary_ledger&.event
  end

  # A transfer's incoming side is categorized when it's created, so only a
  # repaying ledger item has transactions to categorize here.
  def repaying_transactions = transactions_of(repaying_ledger_item)

  # The transfer whose incoming side was marked as the repayment, if any.
  def repaying_transfer
    repaying_ledger_item.linked_object.disbursement if repaying_ledger_item&.linked_object_type == "Disbursement::Incoming"
  end

  # The sending organization's side of that transfer, which takes on the
  # expense's category.
  def sender_transactions = transactions_of(repaying_transfer&.outgoing_disbursement&.ledger_item)

  def repaid_transactions = transactions_of(repaid_ledger_item)

  # The expense's own category. Once it's repaid in full it's categorized as a
  # repayment, so its category from before then is used.
  def repaid_category
    category = repaid_transactions.filter_map { |t| t.category_mapping&.category }.first
    return category unless category&.slug == CATEGORY_SLUG

    previous = repaid_transactions.lazy.filter_map { |t| previous_category_of(t) }.first
    previous && TransactionCategory.find_or_create_by!(slug: previous["slug"])
  end

  # The money in becomes a repayment, so it doesn't count as income, and the
  # sending side of a transfer marked as the repayment takes on the expense's
  # category (or none, if the expense has none), as it would have had it been
  # sent as a repayment transfer.
  #
  # The expense only becomes a repayment once it's repaid in full, since until
  # then the rest of it is still spending under its own category. Each
  # transaction's category (and whether it was set by hand) is remembered so
  # it can be restored.
  def apply_categories!
    slugs = repaying_transactions.index_with { CATEGORY_SLUG }
    expense_slug = repaid_category&.slug
    sender_transactions.each { |t| slugs[t] = expense_slug }
    if repaid_ledger_item.unrepaid_cents.zero?
      repaid_transactions.each { |t| slugs[t] = CATEGORY_SLUG unless t.category_mapping&.category&.slug == CATEGORY_SLUG }
    end

    update!(previous_categories: slugs.keys.to_h { |t| [snapshot_key(t), category_snapshot(t)] })
    slugs.each do |t, slug|
      TransactionCategoryService.new(model: t).set!(slug:, assignment_strategy: "manual")
    end
  end

  # Once this repayment fails, puts the expense back to the category it had
  # before it was repaid in full, if it no longer is, unless someone has
  # recategorized it since. Only repayment transfers are undone (by rejecting
  # them); a repayment marked between two transactions isn't.
  def revert_categories!
    return if repaid_ledger_item.unrepaid_cents.zero?

    repaid_transactions.each do |t|
      mapping = t.category_mapping
      next unless mapping&.category&.slug == CATEGORY_SLUG

      previous = previous_category_of(t)
      if previous.nil?
        mapping.destroy!
      else
        mapping.update!(
          category: TransactionCategory.find_or_create_by!(slug: previous["slug"]),
          assignment_strategy: previous["assignment_strategy"]
        )
      end
    end
  end

  private

  # The category a repaid transaction had before any repayment of its expense
  # made it a repayment. A transaction that settled since has no snapshot of
  # its own; it inherited the category from its pending transaction.
  def previous_category_of(transaction)
    keys = [snapshot_key(transaction)]
    keys << snapshot_key(transaction.canonical_pending_transaction) if transaction.try(:canonical_pending_transaction)
    snapshots = Repayment.where(ledger_item_id:).order(id: :desc).pluck(:previous_categories)
    snapshots.unshift(previous_categories) if new_record?
    keys.each do |key|
      snapshot = snapshots.find { |categories| categories.key?(key) }
      return snapshot[key] if snapshot
    end
    nil
  end

  def snapshot_key(transaction)
    "#{transaction.class.name}:#{transaction.id}"
  end

  def category_snapshot(transaction)
    mapping = transaction.category_mapping
    return if mapping.nil?

    { "slug" => mapping.category.slug, "assignment_strategy" => mapping.assignment_strategy }
  end

  def transactions_of(ledger_item)
    return [] if ledger_item.nil?

    [
      *ledger_item.canonical_transactions.includes(category_mapping: :category),
      *ledger_item.canonical_pending_transactions.includes(category_mapping: :category)
    ]
  end

  def funded_by_a_disbursement_or_a_ledger_item
    errors.add(:base, "must be funded by either a transfer or a transaction") unless disbursement.present? ^ repaying_ledger_item.present?
  end

  # The event comes from the repaying item's ledger, so this also keeps both
  # sides on the same ledger.
  def repaying_transaction_is_money_in_on_the_same_ledger
    unless event && Repayment.repaying_ledger_items(event, created_by).exists?(repaying_ledger_item.id)
      errors.add(:repaying_ledger_item, "must be settled money in on an organization's ledger")
    end
  end

  def matches_repaying_amount
    errors.add(:amount_cents, "must match the amount of the repaying transaction") unless amount_cents == repaying_ledger_item.amount_cents
  end

  # The disbursement checks that the repayment matches its amount.
  def disbursement_is_a_repayment
    errors.add(:disbursement, "must be a repayment") unless disbursement.nil? || disbursement.transfer_type_repayment?
  end

  def repaid_transaction_is_an_expense_of_the_event
    return if repaid_ledger_item.nil? || event.nil?

    unless Repayment.repayable_ledger_items(event).exists?(repaid_ledger_item.id)
      errors.add(:repaid_ledger_item, "must be an expense of #{event.name}")
    end
  end

  def repays_at_most_what_is_unrepaid
    return if repaid_ledger_item.nil? || amount_cents.nil?

    unrepaid = repaid_ledger_item.unrepaid_cents
    if unrepaid.zero?
      errors.add(:repaid_ledger_item, "has already been repaid")
    elsif amount_cents > unrepaid
      errors.add(:amount_cents, "can't be more than the #{Money.from_cents(unrepaid).format} left to repay on the transaction")
    end
  end

end
