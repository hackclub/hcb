# frozen_string_literal: true

class LegalEntitiesController < ApplicationController
  include MigratesLegalEntityPayees

  before_action :set_legal_entity, only: [:show, :replace]

  def show
    authorize @legal_entity

    render :frame if params[:frame].present? && turbo_frame_request?
  end

  def replace
    authorize @legal_entity

    if @legal_entity.linked_tax_legal_entity?
      flash[:error] = "Update this tax information on #{@legal_entity.tax_legal_entity.name.presence || "the legal entity it comes from"} instead."
      redirect_to legal_entity_path(@legal_entity.tax_legal_entity)
      return
    end

    new_tax_form = @legal_entity.tax_forms.find_by_hashid!(params[:new_tax_form_id])
    authorize new_tax_form, :switch_legal_entity?

    return if reject_unusable_tax_form!(new_tax_form, redirect_to: @legal_entity)

    # A managed entity only holds forms its organization entered, so a form the
    # recipient filed themselves can't move onto its replacement. They choose who's
    # being paid instead, which links the managed entity to one they own.
    if @legal_entity.managed? && !new_tax_form.manual?
      flash[:error] = "This legal entity is managed by #{@legal_entity.managing_event.name}, so it can't switch to the TIN on your tax form. Choose who's being paid instead."
      payee = @legal_entity.managed_payee
      redirect_to payee.present? ? choose_legal_entity_payee_path(payee) : legal_entity_path(@legal_entity)
      return
    end

    if new_tax_form.entity_type != @legal_entity.entity_type
      flash[:error] = "That tax form is for a #{new_tax_form.entity_type}, so it can't replace this #{@legal_entity.entity_type} legal entity. Discard it and submit a new one, or create a separate legal entity."
      redirect_to legal_entity_path(@legal_entity)
      return
    end

    new_le = nil

    ActiveRecord::Base.transaction do
      @legal_entity.lock!

      # Each is archived and replaced below, once the new entity exists.
      linked_managed_les = @legal_entity.linked_managed_legal_entities.not_archived.to_a

      @legal_entity.archive!

      new_le = LegalEntity.create!(
        name: @legal_entity.name,
        tin_hash: new_tax_form.tin_hash,
        entity_type: new_tax_form.entity_type,
        users: @legal_entity.users,
        managing_event: @legal_entity.managing_event,
        banned_reason: @legal_entity.effective_banned_reason
      )
      @legal_entity.update!(replaced_by: new_le)

      @legal_entity.payout_methods.each do |method|
        method.update!(legal_entity: new_le)
      end

      new_tax_form.update!(legal_entity: new_le)

      # The taxpayer's TIN changed, not their bank account. Carry the payout methods
      # over so they don't have to re-enter and re-verify them.
      @legal_entity.payout_methods.each { |payout_method| payout_method.update!(legal_entity: new_le) }

      migrate_pending_payee_assocs(from_le: @legal_entity, to_le: new_le, archive_remaining_payees: true, include_payroll_positions: true)

      carry_over_managed_payee!(from_le: @legal_entity, to_le: new_le) if new_le.managed?

      # Linked managed entities are replaced with ones linked to the new entity.
      linked_managed_les.each do |old_managed_le|
        replace_managed_legal_entity!(old_managed_le, tax_legal_entity: new_le)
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

    # A managed payee keeps its managed entity and links it to the new one.
    if payee&.managed?
      authorize payee, :link_tax_legal_entity?

      link_payee_to_tax_legal_entity(payee) { le.tap(&:save!) }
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

end
