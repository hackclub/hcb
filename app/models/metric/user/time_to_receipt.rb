# frozen_string_literal: true

# == Schema Information
#
# Table name: metrics
#
#  id            :bigint           not null, primary key
#  aasm_state    :string           not null
#  canceled_at   :datetime
#  completed_at  :datetime
#  failed_at     :datetime
#  metric        :jsonb
#  processing_at :datetime
#  type          :string           not null
#  year          :integer
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  subject_id    :bigint
#  subject_type  :string
#
# Indexes
#
#  index_metrics_on_subject                                        (subject_type,subject_id)
#  index_metrics_on_subject_type_and_subject_id_and_type_and_year  (subject_type,subject_id,type,year) UNIQUE
#
class Metric
  module User
    class TimeToReceipt < Metric
      include Subject

      def calculate
        # A transaction's receipts are attached to its ledger item; measure
        # from when the transaction first showed up (its pending time, or its
        # settled time if it never had a pending stage). Only count the user's
        # own transactions (the ledger item's author): uploading a receipt for
        # a teammate's months-old charge says nothing about how quickly they
        # keep up with their own. Round to an integer so the metric stores as
        # a JSON number instead of a decimal string that overflows
        # @hcb.gg/wrapped's formatDuration.
        Receipt.joins("JOIN ledger_items li ON li.id = receipts.receiptable_id")
               .where("EXTRACT(YEAR FROM receipts.created_at) = ?", Metric.year)
               .where(receiptable_type: "Ledger::Item")
               .where(user_id: user.id)
               .where("li.author_id = ?", user.id)
               .average("EXTRACT(EPOCH FROM (receipts.created_at - COALESCE(li.pending_at, li.settled_at)))")
               &.round
      end

    end
  end

end
