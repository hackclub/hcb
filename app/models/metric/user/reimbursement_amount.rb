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
    class ReimbursementAmount < Metric
      include Subject

      # In US dollars: what left the organization for each report paid this
      # year. A report's own amount is in the currency its expenses were
      # submitted in (rupiah, pesos, euros...), so adding those up as dollars
      # showed someone reimbursed $800 in rupiah as $13.9 million. Reimbursing
      # a report converts it at its conversion rate into a payout holding, so
      # sum those instead. For dollar reports the two are the same.
      def calculate
        reports = user.reimbursement_reports.reimbursed.where("EXTRACT(YEAR FROM reimbursed_at) = ?", Metric.year)

        ::Reimbursement::PayoutHolding.where(report: reports).sum(:amount_cents)
      end

    end
  end

end
