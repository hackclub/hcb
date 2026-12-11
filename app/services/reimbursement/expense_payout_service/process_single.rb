# frozen_string_literal: true

module Reimbursement
  module ExpensePayoutService
    class ProcessSingle
      def initialize(expense_payout_id:)
        @expense_payout_id = expense_payout_id
      end

      def run
        raise ArgumentError, "must be a pending expense payout only" unless expense_payout.pending?

        # Locking the row (SELECT ... FOR UPDATE + reload) serialises this against
        # Reimbursement::ExpensePayout#reverse!, which takes the same lock. If an admin reversed
        # the payout between the check above and here, the reload shows it and nothing is sent.
        expense_payout.with_lock do
          next false unless expense_payout.pending?

          expense_payout.mark_in_transit!

          sender_bank_account_id = ColumnService::Accounts.id_of expense_payout.book_transfer_originating_account
          receiver_bank_account_id = ColumnService::Accounts.id_of expense_payout.book_transfer_receiving_account

          ColumnService.post "/transfers/book",
                             idempotency_key: expense_payout.public_id,
                             amount: amount_cents.abs,
                             currency_code: "USD",
                             sender_bank_account_id:,
                             receiver_bank_account_id:,
                             description: expense_payout.short_code_memo

          true
        end
      end

      private

      def amount_cents
        expense_payout.amount_cents
      end

      def expense_payout
        @expense_payout ||= Reimbursement::ExpensePayout.pending.find(@expense_payout_id)
      end

    end
  end
end
