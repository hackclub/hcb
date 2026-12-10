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
    class SpendingByDate < Metric
      include Subject
      include LedgerItems

      def calculate
        spent = items_this_year.where(author_id: user.id, linked_object_type: SPENDING_TYPES)
                               .group(Arel.sql("DATE(ledger_items.datetime)"))
                               .sum(:amount_cents)

        (Date.new(Metric.year, 1, 1)..Date.new(Metric.year, 12, 31)).to_h do |date|
          [date.to_s, (spent[date] || 0) * -1.0]
        end
      end

    end
  end

end
