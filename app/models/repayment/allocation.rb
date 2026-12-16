# frozen_string_literal: true

# == Schema Information
#
# Table name: repayment_allocations
#
#  id                  :bigint           not null, primary key
#  amount_cents        :integer          not null
#  previous_categories :jsonb            not null
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#  ledger_item_id      :bigint           not null
#  repayment_id        :bigint           not null
#
# Indexes
#
#  index_repayment_allocations_on_ledger_item_id                   (ledger_item_id)
#  index_repayment_allocations_on_repayment_id                     (repayment_id)
#  index_repayment_allocations_on_repayment_id_and_ledger_item_id  (repayment_id,ledger_item_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (ledger_item_id => ledger_items.id)
#  fk_rails_...  (repayment_id => repayments.id)
#
# Check Constraints
#
#  repayment_allocations_positive_amount  (amount_cents > 0)
#
# Links a repayment instance to a transaction it repays: an expense of the
# repayment's organization.
#
# Each allocation still covers one expense in full. Partial repayment needs
# separate accounting and category-snapshot handling before it can be enabled.
class Repayment
  class Allocation < ApplicationRecord
    belongs_to :repayment, inverse_of: :allocations
    delegate :disbursement, :event, to: :repayment, allow_nil: true
    belongs_to :repaid_ledger_item, class_name: "Ledger::Item", foreign_key: :ledger_item_id, inverse_of: :repayment_allocations

    scope :not_failed, -> { joins(:repayment).merge(Repayment.not_failed) }

    # Pending and settled expenses on the organization's ledger. Transfers
    # between organizations can't be repaid, except an outgoing repayment
    # transfer once it's deposited, which is the sender's expense now. Nor can
    # account-verification micro-deposits, whose amounts are redacted from
    # transparent ledgers.
    def self.repayable_ledger_items(event)
      repayment_transfers = Repayment.repaying_transfers.where(aasm_state: "deposited")

      event.ledger.items
           .where(status: [:pending, :settled])
           .where("ledger_items.amount_cents < 0")
           .where(
             "ledger_items.linked_object_type IS NULL OR ledger_items.linked_object_type NOT IN (?) OR (ledger_items.linked_object_type = 'Disbursement::Outgoing' AND ledger_items.linked_object_id IN (?))",
             ["Disbursement::Outgoing", "Disbursement::Incoming"], repayment_transfers.select(:id)
           )
           .not_likely_account_verification_related
    end

    # Repayable items that no live repayment covers yet.
    def self.unrepaid_ledger_items(event)
      repayable_ledger_items(event).where.not(id: not_failed.select(:ledger_item_id))
    end

    # Until repayments are read from their own columns, each keeps a copy of
    # its one allocation, so they're already filled in when that release goes
    # out. Maintenance::BackfillRepaymentRepaidLedgerItemsTask copies the rest.
    after_save :copy_onto_repayment

    validates :amount_cents, numericality: { only_integer: true, greater_than: 0 }
    # Ledger item amounts can change later (e.g. a partial refund), so these are
    # only checked when the repayment is made.
    validate :repaid_transaction_is_an_expense_of_the_event, on: :create
    validate :repays_in_full, on: :create
    validate :repaid_transaction_not_already_repaid, on: :create

    def repaid_transactions
      [
        *repaid_ledger_item.canonical_transactions.includes(category_mapping: :category),
        *repaid_ledger_item.canonical_pending_transactions.includes(category_mapping: :category)
      ]
    end

    def repaid_category
      repaid_transactions.filter_map { |t| t.category_mapping&.category }.first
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

      applied_slug = previous_categories.fetch("applied_slug", Repayment::CATEGORY_SLUG)
      reverted = false
      restored_slug = nil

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
        restored_slug = previous&.dig("slug")
      end

      # An override changed the expense's whole chain, so the rest of it
      # (earlier transfers repaying it) follows the expense back.
      Chain.new(repaid_ledger_item).set_category!(slug: restored_slug) if reverted && previous_categories.key?("applied_slug")
    end

    private

    def copy_onto_repayment
      repayment.update_columns(ledger_item_id:, amount_cents:, previous_categories:)
    end

    def snapshot_key(transaction)
      "#{transaction.class.name}:#{transaction.id}"
    end

    def repaid_transaction_is_an_expense_of_the_event
      return if repaid_ledger_item.nil? || event.nil?

      unless Repayment.repayable_ledger_items(event).exists?(repaid_ledger_item.id)
        errors.add(:repaid_ledger_item, "must be an expense of #{event.name}")
      end
    end

    def repays_in_full
      return if repaid_ledger_item.nil? || event.nil?

      unless amount_cents == -repaid_ledger_item.amount_cents
        errors.add(:amount_cents, "must match the full amount of the repaid transaction")
      end
    end

    def repaid_transaction_not_already_repaid
      return if repaid_ledger_item.nil?

      errors.add(:repaid_ledger_item, "has already been repaid") if repaid_ledger_item.repayment_allocations.not_failed.where.not(id:).exists?
    end

  end

end
