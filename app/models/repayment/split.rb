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
#  index_repayment_splits_on_original_disbursement_id_active  (original_disbursement_id) UNIQUE WHERE (canceled_at IS NULL)
#  index_repayment_splits_on_requested_by_id                  (requested_by_id)
#
# Foreign Keys
#
#  fk_rails_...  (original_disbursement_id => disbursements.id)
#  fk_rails_...  (requested_by_id => users.id)
#
class Repayment
  # An internal transfer that turned out to have repaid several expenses (or
  # only partly repaid expenses), redone as repayments: a transfer back undoes
  # it (the reversal), then one repayment transfer per expense sends its share
  # again (each taking its expense's category), plus an internal transfer for
  # any leftover amount. See RepaymentService::Split.
  #
  # Together its transfers move no net money, so they skip balance checks,
  # bypass admin transfer limits, are fronted on both sides, and are
  # auto-approved together when created. If any transfer is rejected before
  # going out, all of them are rejected together and the split is canceled.
  class Split < ApplicationRecord
    has_paper_trail

    # Raised with a message meant for whoever is rejecting or canceling one of
    # the split's transfers.
    class NotRejectableError < ArgumentError; end

    belongs_to :original_disbursement, class_name: "Disbursement"
    belongs_to :requested_by, class_name: "User", optional: true
    has_many :disbursements, foreign_key: :repayment_split_id, inverse_of: :repayment_split, dependent: :restrict_with_exception

    # A canceled split's transfers were all rejected, so its original transfer
    # can be split again.
    scope :active, -> { where(canceled_at: nil) }

    def reversal
      disbursements.find { |d| d.transfer_type_transfer? && d.source_event_id == original_disbursement.event_id }
    end

    def remainder
      disbursements.find { |d| d.transfer_type_transfer? && d.source_event_id == original_disbursement.source_event_id }
    end

    def repayments
      disbursements.select(&:transfer_type_repayment?)
    end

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
    # together, so it can only go ahead if all of them can. Locks the split and
    # then its transfers (the same order approve! and DisbursementService::Nightly
    # use), so none of them can be sent while the rest are being rejected.
    def ensure_rejectable!(member)
      lock!
      members = disbursements.order(:id).lock.to_a
      return ensure_all_rejectable!(members) unless canceled?

      # A canceled split is still rejecting the rest of its transfers (see
      # reject_with!), which are yet to be rejected. Any other one already has
      # been, however the copy being rejected reads.
      return if members.find { |disbursement| disbursement.id == member.id }&.may_mark_rejected?

      raise NotRejectableError, "These transfers have already been rejected."
    end

    # Called after one of the split's transfers was rejected, in the same
    # database transaction: rejects the rest with it and cancels the split, so
    # its original transfer can be split or marked as a repayment again. If one
    # of the rest can't be rejected, this raises and none of them are.
    def reject_with!(rejected, user)
      lock!
      return if canceled?

      others = disbursements.where.not(id: rejected.id).order(:id).lock.to_a
      ensure_all_rejectable!(others)

      update!(canceled_at: Time.current)
      others.each { |disbursement| disbursement.mark_rejected!(user) }
      remap_ledger_items!
    end

    private

    # A rejected transfer's ledger items otherwise only stop counting toward
    # balances after the rejection commits, one item at a time, and partway
    # through an organization's balance would be missing the money it sent
    # back but not the money that came to it. Mapping them here commits the
    # rejection as one state. Money in goes first so that no step along the way
    # puts a balance above where it ends up.
    def remap_ledger_items!
      members = disbursements.reload.to_a
      incoming = members.filter_map { |disbursement| disbursement.incoming_disbursement.ledger_item }
      outgoing = members.filter_map { |disbursement| disbursement.outgoing_disbursement.ledger_item }
      (incoming + outgoing).each(&:map!)
    end

    def ensure_all_rejectable!(members)
      return if members.all?(&:may_mark_rejected?)

      raise NotRejectableError, "These transfers are rejected together, and some of them have already been sent."
    end

  end

end
