# frozen_string_literal: true

module OneTimeJobs
  # Pending bank fees used to be imported without a category, and only got
  # "fiscal-sponsorship-fees" once they settled.
  class BackfillCategoryOnPendingBankFees < ApplicationJob
    def perform
      CanonicalPendingTransaction.bank_fee.where.missing(:category_mapping).find_each(batch_size: 100) do |cpt|
        TransactionCategoryService
          .new(model: cpt)
          .set!(slug: "fiscal-sponsorship-fees", assignment_strategy: "automatic")
      end
    end

  end
end
