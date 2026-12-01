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
    class SpendingByLocation < Metric
      include AppWide

      # Every location is geocoded one Mapbox request at a time, and a year has
      # thousands of them. Wrapped only needs the top few, so stop there.
      LIMIT = 10

      def calculate
        RawStripeTransaction.select(
          "CASE
            WHEN COALESCE(stripe_transaction->'merchant_data'->>'state', '') <> '' THEN
              TRIM(UPPER(
                  CONCAT_WS(' - ',
                      COALESCE(stripe_transaction->'merchant_data'->>'country', ''),
                      COALESCE(stripe_transaction->'merchant_data'->>'state', ''),
                      COALESCE(stripe_transaction->'merchant_data'->>'postal_code', '')
                  )
              ))
            ELSE
              TRIM(UPPER(
                  CONCAT_WS(' - ',
                      COALESCE(stripe_transaction->'merchant_data'->>'country', ''),
                      COALESCE(stripe_transaction->'merchant_data'->>'postal_code', '')
                  )
              ))
          END AS location",
          "(SUM(amount_cents)) * -1 AS amount_spent"
        )
                            .where("EXTRACT(YEAR FROM date_posted) = ?", Metric.year)
                            .group(
                              "CASE
            WHEN COALESCE(stripe_transaction->'merchant_data'->>'state', '') <> '' THEN
              TRIM(UPPER(
                  CONCAT_WS(' - ',
                      COALESCE(stripe_transaction->'merchant_data'->>'country', ''),
                      COALESCE(stripe_transaction->'merchant_data'->>'state', ''),
                      COALESCE(stripe_transaction->'merchant_data'->>'postal_code', '')
                  )
              ))
            ELSE
              TRIM(UPPER(
                  CONCAT_WS(' - ',
                      COALESCE(stripe_transaction->'merchant_data'->>'country', ''),
                      COALESCE(stripe_transaction->'merchant_data'->>'postal_code', '')
                  )
              ))
          END"
                            )
                            .order(Arel.sql("SUM(amount_cents) * -1 DESC"))
                            .limit(LIMIT)
                            .each_with_object({}) { |item, hash| hash[self.geocode(item[:location])] = item[:amount_spent] }

      end

    end
  end

end
