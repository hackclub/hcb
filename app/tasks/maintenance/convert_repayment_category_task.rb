# frozen_string_literal: true

module Maintenance
  # Repaying an expense used to put it, and the money repaying it, under a
  # Repayment category. Since #16285 the expense keeps its category and the
  # money takes the same one. This does that for the repayments made before:
  # it puts the expense back under the category saved when it was repaid, then
  # moves what repaid it there too.
  #
  # Only changes what's still under Repayment, so it leaves alone anything
  # recategorized since, and can be run again. It also leaves what it can't
  # know the category of, to be recategorized by hand: transactions and
  # transfers no repayment links, and expenses that had no other category saved.
  class ConvertRepaymentCategoryTask < MaintenanceTasks::Task
    def collection
      Repayment.all
    end

    def process(repayment)
      Repayment.transaction do
        restore_expense!(repayment)
        convert_repaying_side!(repayment)
      end
    end

    private

    def restore_expense!(repayment)
      transactions = repayment.repaid_transactions
      saved = saved_categories(repayment.repaid_ledger_item).slice(*transactions.map { |t| snapshot_key(t) })
      return if saved.empty?

      transactions.each do |transaction|
        mapping = transaction.category_mapping
        next unless repayment_category?(mapping&.category)

        # One that settled after the repayment copied Repayment from the
        # expense's pending transaction, so it takes that one's saved category.
        previous = saved.fetch(snapshot_key(transaction)) { saved.values.compact.first }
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

    def convert_repaying_side!(repayment)
      category = repayment.repaid_category
      return if repayment_category?(category) # its own category isn't known

      transfer = repayment.disbursement || repayment.repaying_transfer
      source = transfer || repayment.repaying_ledger_item

      [*source.canonical_transactions, *source.canonical_pending_transactions].each do |transaction|
        mapping = transaction.category_mapping
        next unless repayment_category?(mapping&.category)

        category ? mapping.update!(category:) : mapping.destroy!
      end

      return if transfer.nil?

      # What a side that hasn't been imported yet (e.g. a scheduled transfer's
      # incoming side) will take its category from.
      transfer.source_transaction_category = category if repayment_category?(transfer.source_transaction_category)
      transfer.destination_transaction_category = category if repayment_category?(transfer.destination_transaction_category)
      transfer.save! if transfer.changed?
    end

    # The categories an expense's transactions had before it was repaid, nil
    # for none, from the latest repayment that saved one (see
    # Repayment#snapshot_categories!). A saved Repayment was picked by hand
    # before then, so it says nothing about what the expense was for.
    def saved_categories(ledger_item)
      ledger_item.repayments.order(:id).each_with_object({}) do |repayment, saved|
        saved.merge!(
          repayment.previous_categories.reject { |key, previous| key == "applied_slug" || previous&.fetch("slug") == Repayment::CATEGORY_SLUG }
        )
      end
    end

    # As in Repayment#snapshot_key
    def snapshot_key(transaction) = "#{transaction.class.name}:#{transaction.id}"

    def repayment_category?(category) = category&.slug == Repayment::CATEGORY_SLUG

  end
end
