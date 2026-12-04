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
    # What this user was paid through HCB Payments this year, mostly as a
    # contractor on an organization's payroll. Powers the "Payday" slide.
    class ContractorEarnings < Metric
      include Subject

      def calculate
        payments = user.payments_received
                       .successful_or_sent
                       .where("EXTRACT(YEAR FROM COALESCE(payments.successful_at, payments.sent_at)) = ?", Metric.year)
                       .includes(:event, :payroll_position)
                       .to_a

        organizations = payments.group_by(&:event).map do |event, event_payments|
          {
            name: event.name,
            amount: Metric.usd_cents(event_payments),
            roles: event_payments.filter_map { |payment| payment.payroll_position&.title }.uniq,
          }
        end

        {
          amount: organizations.sum { |org| org[:amount] },
          paymentCount: payments.size,
          organizations: organizations.sort_by { |org| -org[:amount] },
        }
      end

    end
  end

end
