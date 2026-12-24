# frozen_string_literal: true

module PayeesHelper
  def new_recipient_transfer_path(destination, event, **opts)
    if destination.to_s == "contractors"
      new_event_payroll_position_path(event_id: event.slug, **opts)
    else
      new_event_payment_path(event_id: event.slug, **opts)
    end
  end

  # The business a payee is paid as, if any. An unlinked managed entity's type
  # is only what the organizer typed in, so it's ignored.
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
