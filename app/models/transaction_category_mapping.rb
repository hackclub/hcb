# frozen_string_literal: true

# == Schema Information
#
# Table name: transaction_category_mappings
#
#  id                      :bigint           not null, primary key
#  assignment_strategy     :text             not null
#  created_at              :datetime         not null
#  updated_at              :datetime         not null
#  categorizable_id        :bigint           not null
#  categorizable_type      :text             not null
#  transaction_category_id :bigint           not null
#
# Indexes
#
#  idx_on_categorizable_type_categorizable_id_f3e1245d19           (categorizable_type,categorizable_id) UNIQUE
#  index_transaction_category_mappings_on_transaction_category_id  (transaction_category_id)
#
# Foreign Keys
#
#  fk_rails_...  (transaction_category_id => transaction_categories.id)
#
class TransactionCategoryMapping < ApplicationRecord
  belongs_to(
    :category,
    class_name: "TransactionCategory",
    foreign_key: :transaction_category_id,
    inverse_of: :transaction_category_mappings
  )
  belongs_to(:categorizable, polymorphic: true)

  enum(
    :assignment_strategy,
    {
      manual: "manual",
      automatic: "automatic",
    },
    default: :automatic,
    validate: true
  )

  # The transaction's ledger item caches this category (Ledger::Item#category),
  # and nothing else saves the item when only a mapping changes: a category set
  # after the transaction's own commit would otherwise never reach it. The
  # import services categorize a transaction before it has a ledger item; the
  # item's first refresh! reads the mapping then.
  #
  # Destroying a transaction leaves its mapping behind (see
  # RawPlaidTransactionService::Delete), so one destroyed later has no
  # transaction either.
  after_commit do
    categorizable&.ledger_item&.refresh_category!
  end

end
