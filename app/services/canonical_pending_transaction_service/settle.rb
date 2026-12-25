# frozen_string_literal: true

module CanonicalPendingTransactionService
  class Settle
    def initialize(canonical_transaction:, canonical_pending_transaction:)
      @canonical_transaction = canonical_transaction
      @canonical_pending_transaction = canonical_pending_transaction
    end

    def run!
      stripe_capture = @canonical_transaction.amount_cents.negative? && @canonical_pending_transaction.raw_pending_stripe_transaction.present?
      # Only the first capture of an outstanding authorization replaces its hold.
      # Read before the mapping below exists: `unsettled?` memoizes a true answer,
      # so it must not be consulted after this transaction settles the hold.
      held_cents = stripe_capture && @canonical_pending_transaction.unsettled? ? @canonical_pending_transaction.amount_cents : 0

      ActiveRecord::Base.transaction do
        CanonicalPendingSettledMapping.create!(
          canonical_transaction: @canonical_transaction,
          canonical_pending_transaction: @canonical_pending_transaction
        )

        if @canonical_transaction.custom_memo.nil?
          @canonical_transaction.custom_memo = @canonical_pending_transaction.custom_memo
          @canonical_transaction.save!
        end

        sync_transaction_category!
      end

      return unless stripe_capture

      # Card charges settle inside the canonical transaction's insert (see
      # CanonicalTransaction), so wait for it to commit. Until then a job can't
      # look the transaction up, and the balance check would sum a ledger item
      # that still shows the hold: it's refreshed by the records' own commit
      # callbacks, which run before this block.
      ActiveRecord.after_all_transactions_commit do
        if @canonical_pending_transaction.amount_cents != @canonical_transaction.amount_cents
          CanonicalPendingTransactionMailer.with(
            canonical_pending_transaction_id: @canonical_pending_transaction.id,
            canonical_transaction_id: @canonical_transaction.id,
          ).notify_settled.deliver_later
        end

        if spending_control = @canonical_transaction.stripe_card.active_spending_control
          SpendingControlService.check_low_balance(
            spending_control,
            ledger_item_id: @canonical_pending_transaction.ledger_item_id,
            balance_change_cents: @canonical_transaction.amount_cents - held_cents
          )
        end
      end
    end

    private

    def sync_transaction_category!
      return unless @canonical_transaction.category.nil?
      return if @canonical_pending_transaction.category.nil?

      mapping = @canonical_pending_transaction.category_mapping

      @canonical_transaction.create_category_mapping!(
        category: mapping.category,
        assignment_strategy: mapping.assignment_strategy,
      )
    end

  end
end
