# frozen_string_literal: true

class LegalEntitiesController < ApplicationController
  before_action :set_legal_entity, only: [:show, :replace]

  def show
    authorize @legal_entity
  end

  def replace
    authorize @legal_entity

    new_tax_form = @legal_entity.tax_forms.find_by_hashid!(params[:new_tax_form_id])
    authorize new_tax_form, :switch_legal_entity?

    return if reject_unusable_tax_form!(new_tax_form, redirect_to: @legal_entity)

    if new_tax_form.entity_type != @legal_entity.entity_type
      flash[:error] = "That tax form is for a #{new_tax_form.entity_type}, so it can't replace this #{@legal_entity.entity_type} legal entity. Discard it and submit a new one, or create a separate legal entity."
      redirect_to legal_entity_path(@legal_entity)
      return
    end

    new_le = nil

    ActiveRecord::Base.transaction do
      # Archiving the entity archives these too, so collect them first.
      linked_managed_les = @legal_entity.linked_managed_legal_entities.not_archived.to_a

      @legal_entity.archive!

      new_le = LegalEntity.create!(
        name: @legal_entity.name,
        tin_hash: new_tax_form.tin_hash,
        entity_type: new_tax_form.entity_type,
        users: @legal_entity.users,
        managing_event: @legal_entity.managing_event
      )

      @legal_entity.payout_methods.each do |method|
        method.update!(legal_entity: new_le)
      end

      new_tax_form.update!(legal_entity: new_le)

      # The taxpayer's TIN changed, not their bank account. Carry the payout methods
      # over so they don't have to re-enter and re-verify them.
      @legal_entity.payout_methods.each { |payout_method| payout_method.update!(legal_entity: new_le) }

      migrate_pending_payee_assocs(from_le: @legal_entity, to_le: new_le, archive_remaining_payees: true, include_payroll_positions: true)

      carry_over_managed_payee!(from_le: @legal_entity, to_le: new_le) if new_le.managed?

      # The managed entities that took their tax information from the old entity
      # can't keep using it (it's archived, and so are they now), and they can't
      # switch entities either, as their TIN is fixed. Each is replaced with a new
      # managed entity linked to the new one, the same way a managed entity of
      # its own is replaced above.
      linked_managed_les.each do |old_managed_le|
        new_managed_le = LegalEntity.create!(
          name: old_managed_le.name,
          entity_type: new_le.entity_type,
          tin_hash: new_le.tin_hash,
          managing_event: old_managed_le.managing_event,
          tax_legal_entity: new_le
        )

        old_managed_le.payout_methods.each { |payout_method| payout_method.update!(legal_entity: new_managed_le) }

        migrate_pending_payee_assocs(from_le: old_managed_le, to_le: new_managed_le, archive_remaining_payees: true, include_payroll_positions: true)
        carry_over_managed_payee!(from_le: old_managed_le, to_le: new_managed_le)
      end
    end

    redirect_to legal_entity_path(new_le)
  end

  def create_from_tax_form
    tax_form = Tax::Form.find_by_hashid!(params[:new_tax_form_id])
    authorize tax_form, :create_legal_entity?

    old_le = LegalEntity.find_by_hashid(params[:old_le_id])
    authorize old_le, :switch? if old_le.present?

    return if reject_unusable_tax_form!(tax_form, redirect_to: old_le || tax_form.legal_entity)

    new_le = nil

    ActiveRecord::Base.transaction do
      new_le = LegalEntity.create!(
        name: params[:name],
        tin_hash: tax_form.tin_hash,
        entity_type: tax_form.entity_type,
        users: [current_user]
      )

      tax_form.update!(legal_entity: new_le)

      # The old entity stays active here (the payee owns both), so only payments
      # that haven't gone out yet move across.
      migrate_pending_payee_assocs(from_le: old_le, to_le: new_le) if old_le.present?
    end

    redirect_to legal_entity_path(new_le)
  end

  def create
    le = LegalEntity.new(
      name: params[:name],
      entity_type: params[:entity_type],
      users: [current_user]
    )

    authorize le

    payee = Payee.find(params[:payee_id]) if params[:payee_id].present?

    # A managed payee (payout details entered by an event) keeps its managed
    # legal entity; the new entity becomes the one it takes tax information from.
    if payee&.managed?
      authorize payee, :link_tax_legal_entity?

      unless payee.legal_entity.needs_tax_legal_entity?
        redirect_to legal_entity_path(payee.legal_entity)
        return
      end

      begin
        ActiveRecord::Base.transaction do
          le.save!
          payee.legal_entity.link_tax_legal_entity!(le)
        end
      rescue ActiveRecord::RecordInvalid => e
        flash[:error] = e.record.errors.full_messages.to_sentence
        redirect_to choose_legal_entity_payee_path(payee)
        return
      end

      flash[:success] = "Payments from #{payee.event.name} will now go to #{le.name}"
      redirect_to legal_entity_path(payee.legal_entity)
      return
    end

    le.save!

    if payee.present?
      authorize payee, :set_legal_entity?

      payee.update!(legal_entity: le)
    end

    flash[:success] = "Legal entity successfully created"

    redirect_to legal_entity_path(le)
  end

  private

  def set_legal_entity
    @legal_entity = LegalEntity.find_by_hashid!(params[:id])
  end

  # A form that never completed, or whose import never produced a fingerprint, has
  # no TIN to move to. Creating an entity from one would leave it with a nil
  # tin_hash, which silently drops it out of 1099 aggregation.
  def reject_unusable_tax_form!(tax_form, redirect_to:)
    return false if tax_form.completed? && tax_form.tin_hash.present?

    flash[:error] = "That tax form isn't finished processing yet. Try again in a few minutes."
    redirect_to legal_entity_path(redirect_to)
    true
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
        pending.each do |payment|
          payment.update!(payee: new_payee)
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
