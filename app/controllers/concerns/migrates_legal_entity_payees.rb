# frozen_string_literal: true

# Moving what's still in flight from one legal entity onto another, for the
# controllers (and MoveManagedLegalEntityTaxFormsTask) that link or replace
# legal entities.
module MigratesLegalEntityPayees
  extend ActiveSupport::Concern

  private

  # A recipient choosing (PayeesController#link_tax_legal_entity) or creating
  # (LegalEntitiesController#create) the legal entity a managed payee's entity
  # takes its tax information from. The block returns that entity; it runs in
  # the linking transaction, so an entity it creates is rolled back if the link
  # is refused. Callers authorize the payee and the entity first.
  def link_payee_to_tax_legal_entity(payee)
    managed_le = payee.legal_entity

    unless managed_le.can_link_tax_legal_entity?
      redirect_to legal_entity_path(managed_le)
      return
    end

    # A banned managed entity stays banned: linking it would spread its ban onto
    # the recipient's own entity (it joins that entity's tax identity), and an
    # admin should decide that, not the recipient.
    if managed_le.tin_banned?
      flash[:error] = "Payments from #{managed_le.managing_event.name} to you have been banned. Contact us if you think this is a mistake."
      redirect_to legal_entity_path(managed_le)
      return
    end

    linked_le = ActiveRecord::Base.transaction do
      tax_legal_entity = yield

      if tax_legal_entity.tin_banned?
        tax_legal_entity.errors.add(:base, "This legal entity is banned.")
        raise ActiveRecord::RecordInvalid, tax_legal_entity
      end

      link_or_replace_managed_legal_entity!(managed_le, tax_legal_entity:)
    end

    redirect_after_linking(linked_le)
  rescue ActiveRecord::RecordInvalid => e
    flash[:error] = link_refused_message(e.record, managed_le)
    redirect_to choose_legal_entity_payee_path(payee)
  end

  # What a recipient is told when a link is refused. Errors on a business they
  # were adding (its name, say) are theirs to fix, and the base errors raised
  # while linking are already written for them; the link's own validations
  # (LegalEntity#tax_legal_entity_constraints) are written for us, and mean
  # something needs looking into.
  def link_refused_message(record, managed_le)
    return record.errors.messages_for(:base).to_sentence if record.errors.attribute_names == [:base]
    return record.errors.full_messages.to_sentence unless record.managed?

    "We couldn't use that legal entity for payments from #{managed_le.managing_event.name}. Contact us and we'll sort it out."
  end

  # Links a managed entity to the entity it takes its tax information from,
  # and returns the managed entity that ends up linked.
  #
  # Linking gives it that entity's type, which decides whether its payments
  # need a tax form; payments that already went out keep the type they were
  # sent under (LegalEntity won't change its type once it has any). And a
  # managed entity that already has a TIN of its own (from a form filed on it
  # before linking) keeps it (LegalEntity won't change its TIN). So a managed
  # entity with sent payments whose type would change, or with a TIN other than
  # the entity linked to, is replaced instead of linked in place: the old one
  # keeps its sent payments under the type and TIN they went out with, and the
  # linked entity's tax information supersedes the old one's forms.
  def link_or_replace_managed_legal_entity!(managed_le, tax_legal_entity:)
    ActiveRecord::Base.transaction do
      # Locked (in LegalEntity#link_tax_legal_entity!'s order) before deciding,
      # so the decision is made on what's committed.
      tax_legal_entity.lock!
      managed_le.lock!
      # Its payees too, last in that order: until this commits, the organizer
      # can't change their email (PayeesController#update locks the payee), so
      # the recipient checked below is the one the link is made for.
      payees = managed_le.payees.lock.to_a

      # Checked by callers too, but before these locks: a link made in the
      # meantime (from another tab, say) is fixed, and replacing would undo it.
      if managed_le.linked_tax_legal_entity?
        managed_le.errors.add(:base, "This legal entity already takes its tax information from another legal entity.")
        raise ActiveRecord::RecordInvalid, managed_le
      end

      managed_le.hand_over_electronic_consent!(tax_legal_entity)

      type_would_change = managed_le.entity_type != tax_legal_entity.entity_type && managed_le.payments.successful_or_sent.exists?
      tin_would_change = managed_le.tin_hash.present? && managed_le.tin_hash != tax_legal_entity.tin_hash

      unless type_would_change || tin_would_change
        managed_le.link_tax_legal_entity!(tax_legal_entity)
        next managed_le
      end

      # Replacing an archived entity would bring it back as an active one.
      if managed_le.archived?
        managed_le.errors.add(:base, "This legal entity was archived, so it can't be linked to another one.")
        raise ActiveRecord::RecordInvalid, managed_le
      end

      # Linking in place checks that the payee is the chosen entity's
      # (LegalEntity#tax_legal_entity_constraints), but a replacement is linked
      # before it has a payee, so that check can't see one: it's made here
      # instead, for every payee whose email the replacement will carry over.
      if payees.empty? || !payees.map(&:email).uniq.all? { |email| tax_legal_entity.users.exists?(email:) }
        managed_le.errors.add(:tax_legal_entity, "must belong to the recipient")
        raise ActiveRecord::RecordInvalid, managed_le
      end

      replace_managed_legal_entity!(managed_le, tax_legal_entity:)
    end
  end

  # Where a recipient goes once they've linked a managed entity: back to the
  # contract they're onboarding for, if linking was all it was waiting on (as
  # Tax::FormsController does after a tax form), otherwise to the managed entity.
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

  # A managed entity's link to the entity it takes its tax information from is
  # fixed, so pointing it somewhere else means replacing it: the old managed
  # entity is archived (payments that already went out stay on it, under the tax
  # information they were sent with) and a new one linked to `tax_legal_entity`
  # takes over its payout methods, its pending payments and positions, and its
  # payee.
  #
  # Runs inside the caller's transaction. Locks in LegalEntity#link_tax_legal_entity!'s
  # order, so the entity linked to can't be archived after its replacement is
  # checked against it.
  def replace_managed_legal_entity!(old_managed_le, tax_legal_entity:)
    tax_legal_entity.lock!
    old_managed_le.lock!

    old_managed_le.archive! unless old_managed_le.archived?

    # Created unlinked and with no TIN, then linked: LegalEntity#link_tax_legal_entity!
    # is the one place that decides what a managed entity copies from the entity
    # it's linked to (its type and TIN) and checks the link is allowed.
    new_managed_le = LegalEntity.create!(
      name: old_managed_le.name,
      entity_type: old_managed_le.entity_type,
      managing_event: old_managed_le.managing_event,
      # Archived and unlinked, the old entity may no longer share a tax
      # identity with anything, so a ban on it would otherwise be lost.
      banned_reason: old_managed_le.effective_banned_reason
    )
    new_managed_le.link_tax_legal_entity!(tax_legal_entity)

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

    old_payee = from_le.managed_payee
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
