# frozen_string_literal: true

module Maintenance
  # Deletes the Repayment category's row, now that it's gone from
  # db/data/transaction_categories.json. Otherwise an old link that filters by
  # it would still find it, and looking up its definition raises. Foreign keys
  # stop this if anything is still under it.
  class DeleteRepaymentCategoryTask < MaintenanceTasks::Task
    no_collection

    def process
      TransactionCategory.where(slug: "repayment").delete_all
    end

  end
end
