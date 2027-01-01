# frozen_string_literal: true

class LegalEntity
  # Linking and replacing managed legal entities, and moving pending work
  # between legal entities. Every path that links a managed entity (the payee
  # flow, the admin queue and the payee import) goes through
  # #link_managed_legal_entity!, so they refuse the same things.
  module Linking
    # Work that moves to the new entity when a payee's entity is replaced.
    PENDING_PAYMENT_STATES = [:pending_legal_entity, :under_review].freeze
    ACTIVE_POSITION_STATES = [:under_review, :onboarding, :onboarded, :expired].freeze

    private

    # Raises ActiveRecord::RecordInvalid, with the reason as a base error, when
    # the link is refused. Returns the managed entity that ends up linked.
    def link_managed_legal_entity!(managed_le, tax_legal_entity:)
      refuse_link!(managed_le, "Only an active managed legal entity that isn't linked yet can be linked.") unless managed_le.can_link_tax_legal_entity?
      # Linking would spread the ban onto the recipient's own entity.
      refuse_link!(managed_le, "This managed legal entity is banned.") if managed_le.tin_banned?
      refuse_link!(tax_legal_entity, "This legal entity is banned.") if tax_legal_entity.tin_banned?

      link_or_replace_managed_legal_entity!(managed_le, tax_legal_entity:)
    end

    def refuse_link!(record, message)
      record.errors.add(:base, message)
      raise ActiveRecord::RecordInvalid, record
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

        # The replacement has no payee yet, so its "must belong to the recipient"
        # validation can't run. Check every payee whose work moves onto it here.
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

      # An unlinked old entity's sent payments count toward the new target's TIN
      # (now, or once it has one). A relinked one stays under its old link.
      old_managed_le.replaced_by = new_managed_le
      old_managed_le.tin_hash ||= tax_legal_entity.tin_hash unless old_managed_le.linked_tax_legal_entity?
      old_managed_le.save!

      old_managed_le.payout_methods.each { |payout_method| payout_method.update!(legal_entity: new_managed_le) }

      migrate_pending_payee_assocs(from_le: old_managed_le, to_le: new_managed_le, archive_remaining_payees: true, include_payroll_positions: true)
      carry_over_managed_payee!(from_le: old_managed_le, to_le: new_managed_le)

      new_managed_le
    end

    # A managed entity always has a payee. migrate_pending_payee_assocs makes one
    # if anything was pending; otherwise make one here.
    def carry_over_managed_payee!(from_le:, to_le:)
      return if to_le.payees.exists?

      old_payee = from_le.managed_payee
      to_le.payees.create!(
        event: old_payee.event,
        display_name: carried_over_name(old_payee, to_le),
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
                        display_name: carried_over_name(payee, to_le),
                        email: payee.email,
                        legal_entity: to_le
                      )

          # The new entity may already be payable (so the payment can go out now)
          # or be a different type (so requires_tax_form may change).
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

    # Payee names weren't always required. So that its copy can be saved, one
    # saved blank takes the entity's name, or that of the recipient's entity
    # it's linked to. The email is the last resort.
    def carried_over_name(payee, legal_entity)
      payee.display_name.presence || legal_entity.name.presence || legal_entity.tax_legal_entity&.name.presence || payee.email
    end

    def pending_payee_work?(payee)
      payee.payments.where(aasm_state: PENDING_PAYMENT_STATES).exists? ||
        payee.payroll_positions.where(aasm_state: ACTIVE_POSITION_STATES).exists?
    end
  end

end
