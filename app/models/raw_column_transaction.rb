# frozen_string_literal: true

# == Schema Information
#
# Table name: raw_column_transactions
#
#  id                 :bigint           not null, primary key
#  amount_cents       :integer
#  column_transaction :jsonb
#  column_transfer    :jsonb
#  date_posted        :date
#  description        :text
#  transaction_index  :integer
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  column_report_id   :string
#
# Indexes
#
#  index_raw_column_txs_on_report_and_index  (column_report_id,transaction_index)
#
class RawColumnTransaction < ApplicationRecord
  has_one :canonical_transaction, as: :transaction_source

  after_create :canonize, if: -> { canonical_transaction.nil? }
  after_create if: -> { transaction_id&.start_with?("admt_") } do
    Rails.error.unexpected("Manual Column transfer (admt_) imported", context: { raw_column_transaction_id: id, transaction_id: })
  end

  def canonize
    ct = create_canonical_transaction!(
      amount_cents:,
      memo:,
      date: date_posted,
    )

    raw_pending_column_transaction = RawPendingColumnTransaction.find_by(column_id: column_transaction["transaction_id"])

    if raw_pending_column_transaction&.canonical_pending_transaction
      CanonicalPendingTransactionService::Settle.new(
        canonical_transaction: ct,
        canonical_pending_transaction: raw_pending_column_transaction.canonical_pending_transaction
      ).run!
    end

    TransactionCategoryService.new(model: ct).sync_from_gusto!
  end

  def memo
    transaction_id = column_transaction["transaction_id"]
    if transaction_id.start_with? "acht" # TODO: use `transaction_type` instead
      ach_transfer = ColumnService.ach_transfer(transaction_id)

      return "#{ach_transfer["company_name"]} #{ach_transfer["company_entry_description"]}"
    elsif transaction_id.start_with? "book"
      book_transfer = ColumnService.get "/transfers/book/#{transaction_id}"

      return book_transfer["description"]
    elsif transaction_id.start_with? "wire"
      wire = ColumnService.get "/transfers/wire/#{transaction_id}"

      return wire["originator_name"]
    elsif transaction_id.start_with? "swft_"
      wire = ColumnService.get "/transfers/international-wire/#{transaction_id}"

      return wire["originator_name"]
    elsif transaction_id.start_with? "ipay_"
      return "INTEREST"
    elsif transaction_id.start_with? "rttr_"
      realtime = ColumnService.get "/transfers/realtime/#{transaction_id}"

      return realtime["description"]
    end
    raise
  rescue
    if amount_cents.positive?
      "DEPOSIT"
    else
      "DEBIT"
    end
  end

  def transaction_type
    column_transaction["transaction_type"]
  end

  def transaction_id
    column_transaction["transaction_id"]
  end

  def ach_company_id
    return unless transaction_id&.start_with?("acht")

    Rails.cache.fetch([self, "ach_company_id"], skip_nil: true) { remote_object&.dig("company_id") }
  end

  # Column's transfer object for this transaction. This is a live API call, so
  # it is memoized per instance; callers should read it once rather than per
  # field. Failed lookups return nil.
  def remote_object
    return @remote_object if defined?(@remote_object)

    @remote_object = fetch_remote_object
  end

  private

  def remote_object_path
    transaction_id = column_transaction["transaction_id"]
    if transaction_id.start_with? "acht"
      "/transfers/ach/#{transaction_id}"
    elsif transaction_id.start_with? "book"
      "/transfers/book/#{transaction_id}"
    elsif transaction_id.start_with? "wire"
      "/transfers/wire/#{transaction_id}"
    elsif transaction_id.start_with? "swft_"
      "/transfers/international-wire/#{transaction_id}"
    elsif transaction_id.start_with? "rttr_"
      "/transfers/realtime/#{transaction_id}"
    end
  end

  def fetch_remote_object
    path = remote_object_path
    return nil if path.nil?

    ColumnService.get(path)
  rescue
    nil
  end

end
