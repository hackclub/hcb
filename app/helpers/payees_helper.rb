# frozen_string_literal: true

module PayeesHelper
  def new_recipient_transfer_path(destination, event, **opts)
    if destination.to_s == "contractors"
      new_event_payroll_position_path(event_id: event.slug, **opts)
    else
      new_event_payment_path(event_id: event.slug, **opts)
    end
  end

  # The business that payments to this payee are actually sent to, when it isn't
  # the person themselves: the payee's own business legal entity, or the one a
  # managed payee's legal entity takes its tax information from. Nil for
  # individuals and for payees that don't have a legal entity yet, and for a
  # managed payee the recipient hasn't linked: its name and type are only what
  # the organization typed in, not something the recipient told us.
  def payee_business_entity(payee)
    legal_entity = payee.legal_entity
    return if legal_entity.nil? || (legal_entity.managed? && !legal_entity.linked_tax_legal_entity?)

    tax_entity = legal_entity.tax_entity
    tax_entity unless tax_entity.person?
  end

  def updated_recipient_transfer_path(destination, destination_id, **opts)
    if destination.to_s == "contractors"
      payroll_position_path(destination_id, **opts)
    else
      payment_path(id: destination_id, **opts)
    end
  end
end
