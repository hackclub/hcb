# frozen_string_literal: true

module Maintenance
  # Pending bank fees used to be imported without a category, and only got
  # "fiscal-sponsorship-fees" once they settled.
  # BankFee#create_raw_pending_bank_fee_transaction_and_cpt now sets it when it
  # creates the pending transaction; this does the same for the ones it missed.
  class BackfillPendingBankFeeCategoriesTask < MaintenanceTasks::Task
    def collection
      CanonicalPendingTransaction.bank_fee.where.missing(:category_mapping)
    end

    def process(canonical_pending_transaction)
      TransactionCategoryService
        .new(model: canonical_pending_transaction)
        .set!(slug: "fiscal-sponsorship-fees", assignment_strategy: "automatic")
    end

  end
end
