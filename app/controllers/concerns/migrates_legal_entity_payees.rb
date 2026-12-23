# frozen_string_literal: true

# The controller side of LegalEntity::Linking: redirects and messages.
module MigratesLegalEntityPayees
  extend ActiveSupport::Concern
  include LegalEntity::Linking

  private

  # The block returns the entity to link to. It runs inside the transaction, so
  # an entity it creates is rolled back if linking fails.
  def link_payee_to_tax_legal_entity(payee)
    managed_le = payee.legal_entity

    unless managed_le.can_link_tax_legal_entity?
      redirect_to legal_entity_path(managed_le)
      return
    end

    # Linking would spread the ban onto the recipient's own entity.
    if managed_le.tin_banned?
      flash[:error] = "Payments from #{managed_le.managing_event.name} to you have been banned. Contact us if you think this is a mistake."
      redirect_to legal_entity_path(managed_le)
      return
    end

    linked_le = ActiveRecord::Base.transaction do
      link_managed_legal_entity!(managed_le, tax_legal_entity: yield)
    end

    redirect_after_linking(linked_le)
  rescue ActiveRecord::RecordInvalid => e
    flash[:error] = link_refused_message(e.record, managed_le)
    redirect_to choose_legal_entity_payee_path(payee)
  end

  # Base errors and errors on a new business are user-facing; link validation
  # errors on the managed entity aren't.
  def link_refused_message(record, managed_le)
    return record.errors.messages_for(:base).to_sentence if record.errors.attribute_names == [:base]
    return record.errors.full_messages.to_sentence unless record.managed?

    "We couldn't use that legal entity for payments from #{managed_le.managing_event.name}. Contact us and we'll sort it out."
  end

  def redirect_after_linking(linked_le)
    flash[:success] = "Got it. Payments from #{linked_le.managing_event.name} will be reported under " \
                      "#{helpers.tax_information_label(linked_le.tax_legal_entity)}."

    position = linked_le.payroll_positions.onboarding.order(:created_at).last

    if position.present? && linked_le.payable?
      redirect_to onboarding_payroll_position_path(position)
    else
      redirect_to legal_entity_path(linked_le)
    end
  end
end
