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
    class SpendingByUser < Metric
      include AppWide
      include LedgerItems

      # Each user's spending, added up the same way as Metric::User::TotalSpent
      # (the "you spent" number), so a user's rank always matches it.
      # Disbursements aren't spending (see SPENDING_TYPES): they move money
      # between organizations, and counting the people who request them ranked
      # staff above everyone else. The system user isn't a person, so it's left
      # out too.
      def calculate
        items_this_year.where(linked_object_type: SPENDING_TYPES)
                       .where.not(author_id: [nil, ::User::SYSTEM_USER_ID])
                       .group(:author_id)
                       .having(Arel.sql("#{AMOUNT_SPENT} > 0"))
                       .order(Arel.sql("#{AMOUNT_SPENT} DESC"))
                       .pluck(:author_id, Arel.sql(AMOUNT_SPENT))
                       .to_h { |user_id, spent| [user_id, spent.to_i] }
      end

      def metric
        # Unfortunately, jsonb columns don't maintain key order, so we have to re-sort. (json columns will keep key order tho)
        Rails.cache.fetch("#{cache_key_with_version}/metric", expires_in: 1.week) do
          # json doesn't support integer keys, so we have to convert them from strings back to ints
          super.sort_by { |_, spent| -spent }.to_h.transform_keys { |user_id| user_id.to_i }
        end
      end

    end
  end

end
