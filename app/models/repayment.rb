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
  # Repayments used to be categorized as this. Now a repayment takes the
  # category of what it repays (see Repayment::Chain), so it's hidden from
  # category pickers until the transactions still under it are migrated.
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

  def self.received_ledger_items
    live = not_failed
    Ledger::Item.where(id: live.select(:repaying_ledger_item_id))
                .or(Ledger::Item.where(linked_object_type: "Disbursement::Incoming", linked_object_id: live.select(:disbursement_id)))
  end

  # Pending and settled expenses on the organization's ledger. Transfers
  # between organizations can't be repaid, except an outgoing repayment
  # transfer once it's deposited, which is the sender's expense now. Nor can
  # account-verification micro-deposits, whose amounts are redacted from
  # transparent ledgers.
  def self.repayable_ledger_items(event)
    repayment_transfers = repaying_transfers.where(aasm_state: "deposited")

    event.ledger.items
         .where(status: [:pending, :settled])
         .where("ledger_items.amount_cents < 0")
         .where(
           "ledger_items.linked_object_type IS NULL OR ledger_items.linked_object_type NOT IN (?) OR (ledger_items.linked_object_type = 'Disbursement::Outgoing' AND ledger_items.linked_object_id IN (?))",
           ["Disbursement::Outgoing", "Disbursement::Incoming"], repayment_transfers.select(:id)
         )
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

  # Ledger item id => how much of its cost live repayments haven't covered, in
  # one query for the lot (see unrepaid_cents_expression).
  def self.unrepaid_cents_by_item(items)
    return {} if items.empty?

    repaid = not_failed.where(ledger_item_id: items.map(&:id)).group(:ledger_item_id).sum("repayments.amount_cents")
    items.to_h { |item| [item.id, [-item.amount_cents - repaid.fetch(item.id, 0), 0].max] }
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
  #   been sent as a repayment, for admins or members of both organizations
  #   (since marking or splitting it updates both organizations' books).
  # Without a user, nothing is.
  #
  # Transfers that undo or redo one as repayments (see Repayment::Split)
  # aren't offered, nor is a transfer that's being split.
  #
  # A ledger item reads as settled once its money is fronted or its transfer
  # is approved, and either can still fall through with nothing to undo the
  # link. So the money must have actually arrived: a settled transaction,
  # and for a transfer, one that has been deposited.
  def self.backfillable_transfers(event)
    Disbursement.where(transfer_type: ["transfer", "payment"], source_subledger_id: nil, destination_subledger_id: nil, aasm_state: "deposited", repayment_split_id: nil)
                .where.not(source_event_id: event.id)
                .where.not(id: Split.active.select(:original_disbursement_id))
  end

  def self.repaying_ledger_items(event, user = nil)
    transfers = backfillable_transfers(event)
    if user.nil?
      transfers = transfers.none
    elsif !user.admin?
      transfers = if user.member_events.exists?(event.id)
                    transfers.where(source_event_id: user.member_events.select(:id))
                  else
                    transfers.none
                  end
    end
    own_money_in = Authz.for(user).allowed_to?(:link_money_in_as_repayment?, event)

    event.ledger.items
         .where(status: :settled)
         .where("ledger_items.amount_cents > 0")
         .where("EXISTS (SELECT 1 FROM canonical_transactions WHERE canonical_transactions.ledger_item_id = ledger_items.id)")
         .where(
           "(? AND (ledger_items.linked_object_type IS NULL OR ledger_items.linked_object_type IN (?))) OR (ledger_items.linked_object_type = 'Disbursement::Incoming' AND ledger_items.linked_object_id IN (?))",
           own_money_in, REPAYING_LINKED_OBJECT_TYPES, transfers.select(:id)
         )
         .not_likely_account_verification_related
  end

  # Transfers that repaid something, either sent as a repayment or marked as
  # one afterwards (through their incoming side).
  def self.repaying_transfers
    live = not_failed
    marked = Ledger::Item.where(linked_object_type: "Disbursement::Incoming", id: live.select(:repaying_ledger_item_id)).select(:linked_object_id)
    Disbursement.where(id: live.select(:disbursement_id)).or(Disbursement.where(id: marked))
  end

  # An outgoing transfer is linked through its incoming side, the money in on
  # the recipient's ledger. Nil until the transfer has been sent. An outgoing
  # repayment transfer is an expense of the sender's that can be repaid in
  # turn, so it's linked itself.
  def self.markable_item(ledger_item)
    return ledger_item unless ledger_item.linked_object_type == "Disbursement::Outgoing"
    return ledger_item if repaying_transfers.exists?(ledger_item.linked_object_id)

    ledger_item.linked_object.disbursement.incoming_disbursement.ledger_item
  end

  # Money in that hasn't already been marked as repaying something.
  def self.unused_repaying_ledger_items(event, user = nil)
    repaying_ledger_items(event, user).where.not(id: where.not(repaying_ledger_item_id: nil).select(:repaying_ledger_item_id))
  end

  # What a ledger item could be marked as a repayment with: for an unrepaid
  # expense (pending or settled), unused money in of no more than what's left
  # to repay; for unused money in, unrepaid expenses with at least that much
  # left to repay, limited to what the user may link. The money in repays that
  # much of the expense.
  def self.match_candidates(ledger_item, user = nil)
    event = ledger_item.primary_ledger&.event
    return Ledger::Item.none if event.nil?

    expenses = unrepaid_ledger_items(event)
    if ledger_item.amount_cents.negative?
      return Ledger::Item.none unless expenses.exists?(ledger_item.id)

      unused_repaying_ledger_items(event, user).where(amount_cents: ..ledger_item.unrepaid_cents)
    else
      return Ledger::Item.none unless unused_repaying_ledger_items(event, user).exists?(ledger_item.id)

      expenses.where(unrepaid_cents_expression.gteq(ledger_item.amount_cents))
    end
  end

  # A transfer from another organization's money in, which can repay several
  # expenses (or part of the transfer) by being split (see RepaymentService::Split).
  #
  # A payment, or a transfer a fee was charged on, isn't one: the transfers
  # that would redo it are plain transfers and repayments with no fee. It can
  # still be marked as repaying one expense for its full amount.
  def self.splittable_transfer?(ledger_item)
    return false unless incoming_transfer?(ledger_item)

    transfer = ledger_item.linked_object&.disbursement
    transfer.present? && transfer.transfer_type_transfer? && !transfer.should_charge_fee?
  end

  def self.incoming_transfer?(ledger_item)
    ledger_item.linked_object_type == "Disbursement::Incoming" && ledger_item.amount_cents.positive?
  end

  # Whether "Mark as repaid" / "Mark as a repayment" has anything to offer: a
  # transfer that can be used just needs some expense left to repay, since it
  # can be split across several or partially allocated; anything else needs
  # one it fits in whole.
  def self.markable?(ledger_item, user)
    event = ledger_item.primary_ledger&.event
    if splittable_transfer?(ledger_item) && event
      unused_repaying_ledger_items(event, user).exists?(ledger_item.id) && unrepaid_ledger_items(event).exists?
    else
      match_candidates(ledger_item, user).exists?
    end
  end

  # True when the user is a member of only one side of an otherwise
  # backfillable transfer, so the transaction menu can still offer "Mark as a
  # repayment" and explain why membership in both organizations is required.
  def self.needs_both_orgs_to_mark?(ledger_item, user)
    return false if user.nil? || user.admin?
    return false unless incoming_transfer?(ledger_item)

    event = ledger_item.primary_ledger&.event
    return false if event.nil?

    transfer = ledger_item.linked_object.disbursement
    in_source = user.member_events.exists?(transfer.source_event_id)
    in_destination = user.member_events.exists?(event.id)
    return false unless in_source ^ in_destination

    # With no expense it could repay, there's nothing to offer either way.
    expenses = unrepaid_ledger_items(event)
    expenses = expenses.where(unrepaid_cents_expression.gteq(ledger_item.amount_cents)) unless splittable_transfer?(ledger_item)
    return false unless expenses.exists?

    event.ledger.items
         .where(id: ledger_item.id, status: :settled, linked_object_type: "Disbursement::Incoming")
         .where("ledger_items.amount_cents > 0")
         .where("EXISTS (SELECT 1 FROM canonical_transactions WHERE canonical_transactions.ledger_item_id = ledger_items.id)")
         .where(linked_object_id: backfillable_transfers(event).select(:id))
         .where.not(id: where.not(repaying_ledger_item_id: nil).select(:repaying_ledger_item_id))
         .not_likely_account_verification_related
         .exists?
  end

  # The organization whose expenses were repaid.
  def event
    disbursement&.destination_event || repaying_ledger_item&.primary_ledger&.event
  end

  # The transfer whose incoming side was marked as the repayment, if any.
  def repaying_transfer
    repaying_ledger_item.linked_object.disbursement if repaying_ledger_item&.linked_object_type == "Disbursement::Incoming"
  end

  def repaid_transactions = transactions_of(repaid_ledger_item)

  # The expense's own category.
  def repaid_category
    repaid_transactions.filter_map { |t| t.category_mapping&.category }.first
  end

  # The repaying side, and anything already linked to either side, takes the
  # repaid expense's category, or none if it has none (see Chain).
  def apply_categories!
    Chain.new(repaid_ledger_item).set_category!(slug: repaid_category&.slug)
  end

  # Records the repaid transactions' categories before a repayment changes
  # them (an admin's category override), so rejecting it can undo that.
  def snapshot_categories!(applied_slug:)
    snapshot = repaid_transactions.to_h do |t|
      mapping = t.category_mapping
      [snapshot_key(t), mapping && { "slug" => mapping.category.slug, "assignment_strategy" => mapping.assignment_strategy }]
    end
    update!(previous_categories: snapshot.merge("applied_slug" => applied_slug))
  end

  # Puts each repaid transaction back to the category it had before, unless
  # someone has recategorized it since. Only repayment transfers are undone
  # (by rejecting them); a repayment marked between two transactions isn't.
  # Only repayments that changed the repaid transactions' categories have a
  # snapshot: an admin's override, or ones made under the old Repayment
  # category (whose snapshots have no "applied_slug").
  def revert_categories!
    return if previous_categories.blank?

    applied_slug = previous_categories.fetch("applied_slug", CATEGORY_SLUG)
    reverted = false

    repaid_transactions.each do |t|
      mapping = t.category_mapping
      next unless mapping&.category&.slug == applied_slug

      # A transaction that settled after the repayment has no snapshot of its
      # own; it inherited the category from its pending transaction.
      key = snapshot_key(t)
      key = snapshot_key(t.canonical_pending_transaction) if !previous_categories.key?(key) && t.try(:canonical_pending_transaction)
      previous = previous_categories[key]
      if previous.nil?
        mapping.destroy!
      else
        mapping.update!(
          category: TransactionCategory.find_or_create_by!(slug: previous["slug"]),
          assignment_strategy: previous["assignment_strategy"]
        )
      end
      reverted = true
    end

    # An override changed the expense's whole chain, so the rest of it
    # (earlier transfers repaying it) follows the expense back.
    if reverted && previous_categories.key?("applied_slug")
      chain = Chain.new(repaid_ledger_item)
      chain.set_category!(slug: repaid_category&.slug) if chain.linked?
    end
  end

  private

  def snapshot_key(transaction)
    "#{transaction.class.name}:#{transaction.id}"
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
