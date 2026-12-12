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

      # Each user's spending, added up the same way as Metric::User::TotalSpent
      # (the "you spent" number), so a user's rank always matches it: card
      # spending, ACH transfers that weren't rejected, and checks that weren't
      # rejected or bounced. Each source is summed per user in one pass (a
      # per-user correlated subquery took ~25 minutes). Disbursements aren't
      # spending: they move money between organizations, and counting the
      # people who request them ranked staff above everyone else.
      def calculate
        sql = ActiveRecord::Base.sanitize_sql_array([<<~SQL, { year: Metric.year, system_user_id: ::User::SYSTEM_USER_ID }])
          WITH card AS (
            SELECT stripe_cardholders.user_id, ABS(SUM(raw_stripe_transactions.amount_cents)) AS spent
            FROM raw_stripe_transactions
            JOIN stripe_cardholders ON stripe_cardholders.stripe_id = raw_stripe_transactions.stripe_transaction->>'cardholder'
            WHERE EXTRACT(YEAR FROM raw_stripe_transactions.date_posted) = :year
            GROUP BY stripe_cardholders.user_id
          ),
          ach AS (
            SELECT creator_id AS user_id, ABS(SUM(amount)) AS spent
            FROM ach_transfers
            WHERE rejected_at IS NULL AND EXTRACT(YEAR FROM created_at) = :year
            GROUP BY creator_id
          ),
          all_checks AS (
            SELECT user_id, ABS(SUM(amount)) AS spent
            FROM (
              SELECT creator_id AS user_id, amount FROM checks
              WHERE rejected_at IS NULL AND EXTRACT(YEAR FROM created_at) = :year

              UNION ALL

              SELECT user_id, amount FROM increase_checks
              WHERE increase_status = 'deposited' AND approved_at IS NOT NULL AND EXTRACT(YEAR FROM created_at) = :year
            ) AS checks_and_increase_checks
            GROUP BY user_id
          )
          SELECT user_id, SUM(spent) AS spent
          FROM (
            SELECT * FROM card
            UNION ALL
            SELECT * FROM ach
            UNION ALL
            SELECT * FROM all_checks
          ) AS spending
          WHERE user_id IN (SELECT id FROM users) AND user_id <> :system_user_id
          GROUP BY user_id
          HAVING SUM(spent) > 0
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
