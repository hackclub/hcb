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
  module Hcb
    class TotalRaised < Metric
      include AppWide
      include LedgerItems

      # Money coming in from outside: donations, invoices, check deposits, bank
      # deposits and Stripe fee reimbursements, plus transfers from other
      # organizations that are charged a fee (grants, mostly). Returned
      # transfers and refunds net out on their own items, so they never show up
      # here as money coming in.
      REVENUE_TYPES = %w[Donation Invoice CheckDeposit FeeReimbursementGroup].freeze

      def calculate
        included_in_stats(items_this_year)
          .where("ledger_items.amount_cents > 0")
          .where(<<~SQL.squish, REVENUE_TYPES)
            ledger_items.linked_object_type IS NULL
            OR ledger_items.linked_object_type IN (?)
            OR (ledger_items.linked_object_type = 'Disbursement::Incoming'
                AND EXISTS (SELECT 1 FROM disbursements WHERE disbursements.id = ledger_items.linked_object_id AND disbursements.should_charge_fee))
          SQL
          .sum(:amount_cents)
      end

    end
  end

end
