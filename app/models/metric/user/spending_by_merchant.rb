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
    class SpendingByMerchant < Metric
      include Subject

      def calculate
        RawStripeTransaction.select(
          "raw_stripe_transactions.stripe_transaction->'merchant_data'->>'network_id' AS merchant_network_id",
          "CASE
             WHEN raw_stripe_transactions.stripe_transaction->'merchant_data'->>'name' SIMILAR TO '(SQ|GOOGLE|TST|RAZ|INF|PayUp|IN|INT|\\*)%'
               THEN TRIM(UPPER(raw_stripe_transactions.stripe_transaction->'merchant_data'->>'name'))
             ELSE TRIM(UPPER(SPLIT_PART(raw_stripe_transactions.stripe_transaction->'merchant_data'->>'name', '*', 1)))
           END AS merchant_name",
          "SUM(raw_stripe_transactions.amount_cents) * -1 AS amount_spent"
        )
                            .joins("JOIN stripe_cardholders on raw_stripe_transactions.stripe_transaction->>'cardholder' = stripe_cardholders.stripe_id")
                            .where("EXTRACT(YEAR FROM date_posted) = ?", Metric.year)
                            .where(stripe_cardholders: { user_id: user.id })
                            .group(
                              "raw_stripe_transactions.stripe_transaction->'merchant_data'->>'network_id'",
                              "CASE
                                 WHEN raw_stripe_transactions.stripe_transaction->'merchant_data'->>'name' SIMILAR TO '(SQ|GOOGLE|TST|RAZ|INF|PayUp|IN|INT|\\*)%'
                                   THEN TRIM(UPPER(raw_stripe_transactions.stripe_transaction->'merchant_data'->>'name'))
                                 ELSE TRIM(UPPER(SPLIT_PART(raw_stripe_transactions.stripe_transaction->'merchant_data'->>'name', '*', 1)))
                               END"
                            )
                            .order(Arel.sql("SUM(raw_stripe_transactions.amount_cents) * -1 DESC"))
                            .each_with_object({}) do |item, hash|
                              name = YellowPages::Merchant.lookup(network_id: item.merchant_network_id).name
                              hash[name || item.merchant_name] ||= 0
                              hash[name || item.merchant_name] += item[:amount_spent]
                            end
      end

      # The merchant the user spent the most at, with its logo when
      # YellowPages has one. The metric only keeps names, so the logo is found
      # by name: a merchant YellowPages knows is stored under its YellowPages
      # name, and one it doesn't know keeps the (uppercase) statement name,
      # which matches nothing.
      def top_merchant
        name, = metric&.max_by { |_, amount_spent| amount_spent }
        return if name.nil?

        network_id, = YellowPages::Merchant.merchants.find { |_, merchant| merchant[:name] == name }
        icon = YellowPages::Merchant.lookup(network_id:).icon if network_id

        { name:, icon: }
      end

    end
  end

end
