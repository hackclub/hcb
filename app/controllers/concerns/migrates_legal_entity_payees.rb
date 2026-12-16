# frozen_string_literal: true

# Linking and replacing legal entities, and moving pending work between them.
module MigratesLegalEntityPayees
  extend ActiveSupport::Concern

  # Work that moves to the new entity when a payee's entity is replaced.
  PENDING_PAYMENT_STATES = [:pending_legal_entity, :under_review].freeze
  ACTIVE_POSITION_STATES = [:under_review, :onboarding, :onboarded, :expired].freeze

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

  # Base errors and errors on a new business are user-facing; link validation
  # errors on the managed entity aren't.
  def link_refused_message(record, managed_le)
    return record.errors.messages_for(:base).to_sentence if record.errors.attribute_names == [:base]
    return record.errors.full_messages.to_sentence unless record.managed?

    "We couldn't use that legal entity for payments from #{managed_le.managing_event.name}. Contact us and we'll sort it out."
  end

  # Links in place when possible. If linking would change the type of an entity
  # with sent payments, or its existing TIN, the managed entity is replaced
  # instead. Returns the managed entity that ends up linked.
  def link_or_replace_managed_legal_entity!(managed_le, tax_legal_entity:)
    ActiveRecord::Base.transaction do
      # Same lock order as LegalEntity#link_tax_legal_entity!.
      tax_legal_entity.lock!
      managed_le.lock!
      payees = managed_le.payees.lock.to_a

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

      if managed_le.archived?
        managed_le.errors.add(:base, "This legal entity was archived, so it can't be linked to another one.")
        raise ActiveRecord::RecordInvalid, managed_le
      end

      # The replacement has no payee yet when linked, so check the recipient here,
      # by the same rule as linking in place: the current recipient's email. Also
      # check any other payee whose pending work would move onto the replacement.
      # Other archived payees (an old, mistyped email) keep nothing on it.
      recipient_emails = [managed_le.managed_recipient_email]
      recipient_emails += payees.select { |payee| pending_payee_work?(payee) }.map(&:email)
      recipient_emails.uniq!

      if recipient_emails.any?(&:blank?) || !recipient_emails.all? { |email| tax_legal_entity.users.exists?(email:) }
        managed_le.errors.add(:tax_legal_entity, "must belong to the recipient")
        raise ActiveRecord::RecordInvalid, managed_le
      end

      replace_managed_legal_entity!(managed_le, tax_legal_entity:)
    end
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

  # Archives the managed entity (sent payments stay on it) and moves its payout
  # methods, pending payments, positions and payee onto a new one linked to
  # `tax_legal_entity`. Call inside a transaction.
  def replace_managed_legal_entity!(old_managed_le, tax_legal_entity:)
    tax_legal_entity.lock!
    old_managed_le.lock!

    old_managed_le.archive! unless old_managed_le.archived?

    new_managed_le = LegalEntity.create!(
      name: old_managed_le.name,
      entity_type: old_managed_le.entity_type,
      managing_event: old_managed_le.managing_event,
      banned_reason: old_managed_le.banned_reason
    )
    new_managed_le.link_tax_legal_entity!(tax_legal_entity)

    # An unlinked old entity's sent payments belong to the recipient it's being
    # replaced for, so it takes the target's TIN, or, until the target has one,
    # is counted through replaced_by (see Tax::IdentificationNumber) and picks
    # the TIN up when it's set. A relinked one stays reported under its old link.
    old_managed_le.replaced_by = new_managed_le
    old_managed_le.tin_hash ||= tax_legal_entity.tin_hash unless old_managed_le.linked_tax_legal_entity?
    old_managed_le.save!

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
      pending = payee.payments.where(aasm_state: PENDING_PAYMENT_STATES).to_a
      active_positions = if include_payroll_positions
                           payee.payroll_positions.where(aasm_state: ACTIVE_POSITION_STATES)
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
        # not-yet-payable target leaves them pending, as before. The new entity's
        # type may differ, so requires_tax_form is recomputed.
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

  def pending_payee_work?(payee)
    payee.payments.where(aasm_state: PENDING_PAYMENT_STATES).exists? ||
      payee.payroll_positions.where(aasm_state: ACTIVE_POSITION_STATES).exists?
  end

end
