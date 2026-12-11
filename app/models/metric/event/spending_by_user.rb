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
    class SpendingByUser < Metric
      include Subject

      # Cents each person spent from this organization this year: card
      # purchases, ACH transfers and checks, all as positive amounts. Transfers
      # to other HCB organizations (disbursements) move money rather than spend
      # it, so they're left out, as in Metric::User::TotalSpent.
      def calculate
        sql = ActiveRecord::Base.sanitize_sql([<<~SQL, { event_id: event.id }])
          SELECT user_id, sum(cents_spent) as spent
          FROM (
              SELECT raw_stripe_transactions.amount_cents * -1 AS cents_spent, stripe_cardholders.user_id
              FROM "raw_stripe_transactions"
              LEFT JOIN canonical_transactions ct ON raw_stripe_transactions.id = ct.transaction_source_id AND ct.transaction_source_type = 'RawStripeTransaction'
              LEFT JOIN canonical_event_mappings event_mapping ON ct.id = event_mapping.canonical_transaction_id
              LEFT JOIN "stripe_cardholders" on stripe_cardholders.stripe_id = raw_stripe_transactions.stripe_transaction->>'cardholder'
              WHERE EXTRACT(YEAR FROM raw_stripe_transactions.date_posted) = #{Metric.year}
              AND event_mapping.event_id = :event_id

              UNION ALL

              SELECT ct.amount_cents * -1 AS cents_spent, ach_transfers.creator_id as user_id
              FROM "ach_transfers"
              LEFT JOIN canonical_transactions ct ON CONCAT('HCB-300-', ach_transfers.id) = ct.hcb_code
              LEFT JOIN canonical_event_mappings event_mapping ON ct.id = event_mapping.canonical_transaction_id
              WHERE EXTRACT(YEAR FROM ach_transfers.created_at) = #{Metric.year}
              AND event_mapping.event_id = :event_id

              UNION ALL

              SELECT ct.amount_cents * -1 as cents_spent, increase_checks.user_id
              FROM "increase_checks"
              LEFT JOIN canonical_transactions ct ON CONCAT('HCB-401-', increase_checks.id) = ct.hcb_code
              LEFT JOIN canonical_event_mappings event_mapping ON ct.id = event_mapping.canonical_transaction_id
              WHERE EXTRACT(YEAR FROM increase_checks.created_at) = #{Metric.year}
              AND event_mapping.event_id = :event_id
          ) results
          group by user_id
          ORDER BY spent desc
        SQL

        raw = ActiveRecord::Base.connection.exec_query(sql)

        raw.map { |item| [item["user_id"], item["spent"].to_f] }
           .sort_by { |_, spent| -spent }
           .to_h
      end

    end
  end

end
