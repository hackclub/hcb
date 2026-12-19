# frozen_string_literal: true

# == Schema Information
#
# Table name: canonical_pending_settled_mappings
#
#  id                               :bigint           not null, primary key
#  created_at                       :datetime         not null
#  updated_at                       :datetime         not null
#  canonical_pending_transaction_id :bigint           not null
#  canonical_transaction_id         :bigint           not null
#
# Indexes
#
#  index_canonical_pending_settled_map_on_canonical_pending_tx_id  (canonical_pending_transaction_id)
#  index_canonical_pending_settled_mappings_on_canonical_tx_id     (canonical_transaction_id)
#  index_canonical_pending_settled_mappings_on_updated_at          (updated_at)
#
# Foreign Keys
#
#  fk_rails_...  (canonical_pending_transaction_id => canonical_pending_transactions.id)
#  fk_rails_...  (canonical_transaction_id => canonical_transactions.id)
#
class CanonicalPendingSettledMapping < ApplicationRecord
  belongs_to :canonical_pending_transaction
  belongs_to :canonical_transaction

  after_create_commit do
    # Sometimes a Stripe merchant will capture after an authorization has been
    # reversed. Upon reversal, HCB creates a CanonicalPendingDeclinedMapping
    # for the CanonicalPendingTransaction. So, when a captures happens
    # afterwards, we need to destroy the decline mapping if it's going to be
    # settled to a CanonicalTransaction.
    #
    # Raised from https://github.com/hackclub/hcb/issues/7419
    if canonical_pending_transaction.canonical_pending_declined_mapping
      canonical_pending_transaction.canonical_pending_declined_mapping.destroy!
      Rails.error.unexpected "CPT ##{canonical_pending_transaction.id} had both a decline and a settle mapping. The decline mapping was destroyed."
    end

    move_canonical_transaction_to_pending_ledger_item
  end

  after_commit if: -> { canonical_pending_transaction.ledger_item.present? } do
    canonical_pending_transaction.ledger_item.map!
  end

  private

  # A transaction that arrived before it was matched to its pending transaction
  # got a ledger item of its own (CanonicalTransaction#assign_ledger_item), which
  # people may have tagged, commented on or attached receipts to. When that item
  # holds nothing but this transaction, merge it into the pending transaction's
  # item instead of leaving it behind empty.
  def move_canonical_transaction_to_pending_ledger_item
    pending_item = canonical_pending_transaction.ledger_item
    own_item = canonical_transaction.ledger_item

    if pending_item.present? && own_item.present? && own_item != pending_item &&
       own_item.linked_object_type.nil? &&
       own_item.canonical_pending_transactions.none? &&
       own_item.canonical_transactions.where.not(id: canonical_transaction.id).none?
      begin
        pending_item.absorb(own_item)
        # absorb moved the transaction through its own copy of it. This one
        # may still have commit callbacks to run (Settle saves it in the same
        # transaction), and they would map! the item that was just destroyed.
        canonical_transaction.reload
        return
      rescue ActiveRecord::InvalidForeignKey => e
        # Something else still points at the transaction's own item (a ledger
        # audit task, a repayment), so it can't be destroyed. absorb rolled
        # back; move just the transaction, as before absorb existed.
        Rails.error.report(e, context: { canonical_pending_settled_mapping_id: id, ledger_item_id: own_item.id })
      end
    end

    canonical_transaction.update(ledger_item: pending_item)
  end

end
