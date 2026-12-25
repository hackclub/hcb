# frozen_string_literal: true

# Shared pieces of the admin process screens.
module AdminReviewHelper
  # The state badge in a process screen's header.
  def admin_process_state_badge(record)
    label, color = case record
                   when Invoice
                     [record.state_text, invoice_state_badge(record)]
                   when Disbursement
                     [record.state_text, disbursement_state_badge(record)]
                   else
                     transfer_state_badge(record)
                   end

    tag.span(label, class: "badge #{color} ml-0")
  end

  # An organization and its available balance.
  def admin_review_organization(event)
    balance = tag.span("balance #{render_money event.balance_available_v2_cents}", class: "muted")
    safe_join([link_to(event.name, event, target: "_top"), balance], " · ")
  end

  # A wire or Wise transfer recipient's postal address on one line.
  def admin_recipient_address(transfer)
    [
      transfer.address_line1,
      transfer.address_line2,
      transfer.address_city,
      transfer.address_state,
      transfer.address_postal_code,
      transfer.recipient_country,
    ].compact_blank.join(", ")
  end

  # The organization manager who approved the contractor invoice a payout
  # pays, if it pays one.
  def admin_invoice_approver(payout)
    invoice = payout.try(:payment)&.payroll_invoice
    invoice.reviewed_by if invoice&.approved?
  end

  private

  def disbursement_state_badge(disbursement)
    return "bg-error" if disbursement.rejected?
    return "bg-pending" if disbursement.reviewing?

    "bg-muted"
  end

  def transfer_state_badge(transfer)
    return ["Pending review", "bg-pending"] if transfer.pending?
    return ["Rejected", "bg-error"] if transfer.rejected?
    return ["Failed", "bg-error"] if transfer.try(:failed?)

    [transfer.aasm.current_state.to_s.humanize, "bg-muted"]
  end

end
