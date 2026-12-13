# frozen_string_literal: true

# Moving what's still in flight from one legal entity onto another, for the
# controllers that replace legal entities.
module MigratesLegalEntityPayees
  extend ActiveSupport::Concern

  private

  # A managed entity's link to the entity it takes its tax information from is
  # fixed, so pointing it somewhere else means replacing it: the old managed
  # entity is archived (payments that already went out stay on it, under the tax
  # information they were sent with) and a new one linked to `tax_legal_entity`
  # takes over its payout methods, its pending payments and positions, and its
  # payee.
  def replace_managed_legal_entity!(old_managed_le, tax_legal_entity:)
    old_managed_le.archive! unless old_managed_le.archived?

    new_managed_le = LegalEntity.create!(
      name: old_managed_le.name,
      entity_type: tax_legal_entity.entity_type,
      tin_hash: tax_legal_entity.tin_hash,
      managing_event: old_managed_le.managing_event,
      tax_legal_entity:
    )

    old_managed_le.payout_methods.each { |payout_method| payout_method.update!(legal_entity: new_managed_le) }

    migrate_pending_payee_assocs(from_le: old_managed_le, to_le: new_managed_le, archive_remaining_payees: true, include_payroll_positions: true)
    carry_over_managed_payee!(from_le: old_managed_le, to_le: new_managed_le)

    new_managed_le
  end

  # A managed entity always has a payee. If there were pending payments on the
  # old managed LE, migrate_pending_payee_assocs already created one; if not, we
  # need to create a new one anyways and archive the old one.
  def carry_over_managed_payee!(from_le:, to_le:)
    return if to_le.payees.exists?

    old_payee = from_le.payees.first
    to_le.payees.create!(
      event: old_payee.event,
      display_name: old_payee.display_name,
      email: old_payee.email,
    )
    old_payee.archive! unless old_payee.archived?
  end

  # Payments that already went out stay on the old legal entity: they were paid
  # under the old TIN, and that is the TIN the IRS expects on their 1099.
  #
  # Scans every payee, archived or not: an archived payee can still carry a payment
  # stuck in pending_legal_entity (archiving a payee doesn't cancel its payments),
  # and that payment has to move off an entity we're about to archive or it can
  # never be sent.
  #
  # Payroll positions can be safely moved, since the actual record of
  # what payee a payment is for is stored on individual payments
  def migrate_pending_payee_assocs(from_le:, to_le:, archive_remaining_payees: false, include_payroll_positions: false)
    from_le.payees.find_each do |payee|
      pending = payee.payments.where(aasm_state: [:pending_legal_entity, :under_review]).to_a
      active_positions = if include_payroll_positions
                           payee.payroll_positions.where(aasm_state: [:under_review, :onboarding, :onboarded, :expired])
                         else
                           []
                         end

      if pending.any? || active_positions.any?
        new_payee = payee.event.payees.find_by(legal_entity: to_le) ||
                    payee.event.payees.create!(
                      display_name: payee.display_name,
                      email: payee.email,
                      legal_entity: to_le
                    )

        # Re-point each payment at the new payee and then re-run the payability
        # check: these have been waiting in pending_legal_entity, and moving them
        # onto an already-payable entity is exactly the moment they can proceed.
        # refresh_legal_entity_state! no-ops unless the new entity is payable, so a
        # not-yet-payable target leaves them pending, as before.
        #
        # Whether a payment needs a tax form depends on the type of the entity
        # it's paid through, which a replacement can change (an admin relinking
        # to an entity of another type), so it's recomputed for the new payee.
        pending.each do |payment|
          payment.payee = new_payee
          payment.update_requires_tax_form
          payment.refresh_legal_entity_state!
        end

        active_positions.each do |position|
          position.update!(payee: new_payee)
          position.refresh_onboarding_state!
        end
      end

      # When the old entity is being archived, every payee still pointing at it has
      # to go too. Leaving one active lets its organization send a payment that can
      # never be paid out, because an archived legal entity is never payable.
      payee.archive! if !payee.archived? && (archive_remaining_payees || pending.any?)
    end
  end

end
