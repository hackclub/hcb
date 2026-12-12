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
  # individuals and for payees that don't have a legal entity yet.
  def payee_business_entity(payee)
    tax_entity = payee.legal_entity&.tax_entity
    tax_entity unless tax_entity.nil? || tax_entity.person?
  end

  def updated_recipient_transfer_path(destination, destination_id, **opts)
    if destination.to_s == "contractors"
      payroll_position_path(destination_id, **opts)
    else
      payment_path(id: destination_id, **opts)
    end
  end
end
