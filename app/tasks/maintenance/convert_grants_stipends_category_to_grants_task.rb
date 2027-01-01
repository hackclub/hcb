# frozen_string_literal: true

module Maintenance
  # "Grants / stipends" was renamed to "Grants" by adding a second category
  # (#14208). Moves everything still under the old one, which is gone from
  # db/data/transaction_categories.json, so looking up its definition raises.
  #
  # Uses update_all since nothing else about these records is changing, and
  # recategorizing an approved expense would otherwise send it back to pending.
  class ConvertGrantsStipendsCategoryToGrantsTask < MaintenanceTasks::Task
    # Everywhere a category is stored, then the old category itself.
    def collection
      [:transactions, :outgoing_transfers, :incoming_transfers, :expenses, :repayments, :category]
    end

    def process(step)
      case step
      when :transactions
        TransactionCategoryMapping.where(transaction_category_id: old_category.select(:id)).update_all(transaction_category_id: grants_category.id)
      when :outgoing_transfers
        Disbursement.where(source_transaction_category_id: old_category.select(:id)).update_all(source_transaction_category_id: grants_category.id)
      when :incoming_transfers
        Disbursement.where(destination_transaction_category_id: old_category.select(:id)).update_all(destination_transaction_category_id: grants_category.id)
      when :expenses
        Reimbursement::Expense.with_deleted.where(transaction_category_slug: "grants-stipends").update_all(transaction_category_slug: "grants")
      when :repayments
        # The categories a rejected repayment puts its transactions back to
        Repayment.where("previous_categories::text LIKE ?", '%"grants-stipends"%')
                 .update_all(%q(previous_categories = REPLACE(previous_categories::text, '"grants-stipends"', '"grants"')::jsonb))
      when :category
        old_category.delete_all
      end
    end

    private

    # A relation, so that once it's deleted this matches nothing, rather than
    # every transfer without a category.
    def old_category = TransactionCategory.where(slug: "grants-stipends")

    def grants_category
      @grants_category ||= TransactionCategory.find_or_create_by!(slug: "grants")
    end

  end
end
