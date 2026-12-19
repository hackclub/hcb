# frozen_string_literal: true

# == Schema Information
#
# Table name: repayment_splits
#
#  id                       :bigint           not null, primary key
#  canceled_at              :datetime
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  original_disbursement_id :bigint           not null
#  requested_by_id          :bigint
#
# Indexes
#
#  index_repayment_splits_on_original_disbursement_id         (original_disbursement_id)
#  index_repayment_splits_on_original_disbursement_id_active  (original_disbursement_id) UNIQUE WHERE (canceled_at IS NULL)
#  index_repayment_splits_on_requested_by_id                  (requested_by_id)
#
# Foreign Keys
#
#  fk_rails_...  (original_disbursement_id => disbursements.id)
#  fk_rails_...  (requested_by_id => users.id)
#
class Repayment
  # An internal transfer that turned out to have repaid several expenses,
  # redone as repayments: a transfer back undoes it (the reversal), then one
  # repayment transfer per expense sends the money again, each taking its
  # expense's category. See RepaymentService::Split.
  #
  # Its transfers are reviewed as one: approving or rejecting any of them does
  # the same to all, so the reversal never goes through without the
  # repayments, or the other way around. Together they move no money, so they
  # skip the balance check and are fronted on both sides, which keeps each
  # organization's balance where it was while they're reviewed, even if the
  # recipient already spent the original transfer.
  class Split < ApplicationRecord
    has_paper_trail

    belongs_to :original_disbursement, class_name: "Disbursement"
    belongs_to :requested_by, class_name: "User", optional: true
    has_many :disbursements, foreign_key: :repayment_split_id, inverse_of: :repayment_split, dependent: :restrict_with_exception

    # A canceled split's transfers were all rejected, so its original transfer
    # can be split again.
    scope :active, -> { where(canceled_at: nil) }

    def reversal = disbursements.find(&:transfer_type_transfer?)
    def repayments = disbursements.select(&:transfer_type_repayment?)

    def canceled? = canceled_at.present?

    # Approves all of the split's transfers at once, or none if any can't be
    # (e.g. the approver's limit), so the reversal and repayments never go out
    # without each other.
    def approve!(user)
      transaction do
        lock!
        raise ArgumentError, "This split has been canceled." if canceled?

        members = disbursements.order(:id).lock.to_a
        unless members.all?(&:reviewing?)
          raise ArgumentError, "These transfers are approved together, and some of them are no longer awaiting review."
        end

        members.each { |disbursement| disbursement.approve_without_split(user) }
      end
    end

    # Called before one of the split's transfers is rejected: they're rejected
    # together, so it can only go ahead if all of them can.
    def ensure_rejectable!
      return if canceled?
      return if disbursements.all?(&:may_mark_rejected?)

      raise ArgumentError, "These transfers are rejected together, and some of them have already been sent."
    end

    # Called after one of the split's transfers was rejected: rejects the rest
    # with it and cancels the split, so its original transfer can be split or
    # marked as a repayment again.
    def reject_with!(rejected, user)
      with_lock do
        return if canceled?

        update!(canceled_at: Time.current)
        disbursements.where.not(id: rejected.id).find_each do |disbursement|
          disbursement.mark_rejected!(user) if disbursement.may_mark_rejected?
        end
      end
    end

  end

end
