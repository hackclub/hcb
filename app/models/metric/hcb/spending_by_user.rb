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

      # Gathers every spending row for the year, tagged with the user behind it,
      # and sums per user in one pass. (A per-user correlated subquery scanned
      # raw_stripe_transactions once for every user and took ~25 minutes.)
      def calculate
        sql = ActiveRecord::Base.sanitize_sql_array([<<~SQL, { year: Metric.year }])
          SELECT user_id, SUM(amount) AS spent
          FROM (
            SELECT stripe_cardholders.user_id, raw_stripe_transactions.amount_cents * -1 AS amount
            FROM raw_stripe_transactions
            JOIN stripe_cardholders ON stripe_cardholders.stripe_id = raw_stripe_transactions.stripe_transaction->>'cardholder'
            WHERE EXTRACT(YEAR FROM raw_stripe_transactions.date_posted) = :year

            UNION ALL

            SELECT creator_id, amount FROM ach_transfers WHERE EXTRACT(YEAR FROM created_at) = :year

            UNION ALL

            SELECT requested_by_id, amount FROM disbursements WHERE EXTRACT(YEAR FROM created_at) = :year

            UNION ALL

            SELECT user_id, amount FROM increase_checks WHERE EXTRACT(YEAR FROM created_at) = :year

            UNION ALL

            SELECT creator_id, amount FROM checks WHERE EXTRACT(YEAR FROM created_at) = :year
          ) AS spending
          WHERE user_id IN (SELECT id FROM users)
          GROUP BY user_id
          HAVING SUM(amount) IS NOT NULL
          ORDER BY spent DESC
        SQL

        ActiveRecord::Base.connection.exec_query(sql).to_h { |row| [row["user_id"], row["spent"].to_i] }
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
