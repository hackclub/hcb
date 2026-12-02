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
  module Event
    class TotalRaised < Metric
      include Subject

      def calculate
        TransactionGroupingEngine::Transaction::All.new(event_id: self.event.id, revenue: true, start_date: Date.new(Metric.year, 1, 1), end_date: Date.new(Metric.year, 12, 31)).sum.abs
      end

    end
  end

end
