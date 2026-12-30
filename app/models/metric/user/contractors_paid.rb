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
    # The payroll this user ran this year: payments they sent (approving a
    # contractor's invoice creates one with them as the creator) and how quickly
    # they approved invoices. Powers the "Payroll" slide.
    class ContractorsPaid < Metric
      include Subject

      def calculate
        payments = Payment.paid_in_year(Metric.year).where(creator: user)

        invoices = Payroll::Invoice.approved
                                   .where(reviewed_by: user)
                                   .where("EXTRACT(YEAR FROM payroll_invoices.approved_at) = ?", Metric.year)

        # Invoices a manager uploads on a contractor's behalf are approved in the
        # same request, so they'd drag "how long you took to sign off" to zero.
        # Only the files the invoice was submitted with count: a reviewer can
        # add one of their own to a contractor's invoice before approving it.
        uploaded_by_reviewer = Receipt.where(receiptable_type: "Payroll::Invoice", upload_method: :contractor_invoice)
                                      .where("receipts.receiptable_id = payroll_invoices.id AND receipts.user_id = payroll_invoices.reviewed_by_id")
        median_approval_seconds = invoices.where(uploaded_by_reviewer.arel.exists.not).pick(Arel.sql("PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY EXTRACT(EPOCH FROM payroll_invoices.approved_at - payroll_invoices.created_at))"))

        {
          amount: Metric.usd_cents(payments),
          paymentCount: payments.count,
          # A payee belongs to one organization, so count the person behind it
          # (its legal entity) to avoid counting someone paid by two orgs twice.
          recipientCount: payments.joins(:payee).distinct.count(Arel.sql("COALESCE(payees.legal_entity_id::text, 'payee-' || payees.id)")),
          invoiceCount: invoices.count,
          medianApprovalSeconds: median_approval_seconds&.round,
        }
      end

    end
  end

end
