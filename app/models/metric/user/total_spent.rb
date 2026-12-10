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
    class TotalSpent < Metric
      include Subject
      include LedgerItems

      # Metric::Hcb::SpendingByUser ranks users by this same total in SQL, so
      # change both together.
      def calculate
        items_this_year.where(author_id: user.id, linked_object_type: SPENDING_TYPES).sum(:amount_cents) * -1
      end

    end
  end

end
