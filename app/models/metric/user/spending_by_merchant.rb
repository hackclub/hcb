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
      include LedgerItems

      def calculate
        spending_by_merchant(user_items)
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

      private

      def user_items = items_this_year.where(author_id: user.id)

    end
  end

end
