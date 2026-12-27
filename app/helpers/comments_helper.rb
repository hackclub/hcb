# frozen_string_literal: true

module CommentsHelper
  # The side of a disbursement the commentable is on (a Disbursement::Outgoing or
  # Disbursement::Incoming), for an HcbCode or a Ledger::Item; nil otherwise.
  def disbursement_side_of(commentable)
    case commentable
    when Ledger::Item then commentable.linked_object if commentable.is_disbursement?
    when HcbCode then commentable.outgoing_disbursement || commentable.incoming_disbursement
    end
  end

  # Who a comment shared from this commentable is shared with: the other side
  # of a transfer, or the payee of a payment.
  def shared_commentable_label(commentable)
    case (shared = commentable.shared_commentable)
    when Disbursement then disbursement_side_of(commentable).counterparty_label
    when Payment then shared.payee.display_name
    end
  end
end
