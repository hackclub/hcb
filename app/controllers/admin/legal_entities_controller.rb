# frozen_string_literal: true

module Admin
  class LegalEntitiesController < Admin::BaseController
    include MigratesLegalEntityPayees

    # These change whose tax information payments are reported under, so
    # they're limited to admins; auditors only get read access to the admin area.
    before_action :require_admin, only: [:relink, :move_payment]
    before_action :set_legal_entity, only: [:relink, :move_payment]

    def index
      @page = params[:page] || 1
      @per = safe_per(20)

      relation = LegalEntity.includes(:users, :managing_event, :own_latest_tax_form, tax_legal_entity: :own_latest_tax_form)

      @q = params[:q].presence
      if @q
        relation = relation.left_joins(:users).where("legal_entities.name ILIKE :q OR users.full_name ILIKE :q OR users.email ILIKE :q", q: "%#{LegalEntity.sanitize_sql_like(@q)}%").distinct
      end

      @entity_type = params[:entity_type].presence
      relation = relation.where(entity_type: @entity_type) if @entity_type

      @managed = params[:managed] == "1"
      relation = relation.managed if @managed

      @archived = params[:archived] == "1"
      relation = relation.where.not(archived_at: nil) if @archived

      @legal_entities = relation.order(created_at: :desc).page(@page).per(@per)
    end

    # For a recipient who linked a managed entity to the wrong one of their legal
    # entities. The link itself never changes: payments may already have gone out
    # under it, reported with that entity's tax information. So the managed entity
    # is archived and replaced with one linked to the right entity, which takes
    # over everything still pending. A payment that went out under the wrong link
    # can then be moved across with #move_payment.
    def relink
      unless @legal_entity.managed? && @legal_entity.linked_tax_legal_entity? && !@legal_entity.archived?
        return redirect_to legal_entity_path(@legal_entity), flash: { error: "Only an active managed legal entity that's already linked can be relinked." }
      end

      target = @legal_entity.recipient_legal_entities.find_by_hashid(params[:tax_legal_entity_id])

      if target.nil?
        return redirect_to legal_entity_path(@legal_entity), flash: { error: "Choose one of the recipient's active legal entities." }
      end

      if target == @legal_entity.tax_legal_entity
        return redirect_to legal_entity_path(@legal_entity), flash: { error: "It's already linked to #{target.name}." }
      end

      if target.tin_banned?
        return redirect_to legal_entity_path(@legal_entity), flash: { error: "That legal entity is banned." }
      end

      new_le = ActiveRecord::Base.transaction do
        # In LegalEntity#link_tax_legal_entity!'s lock order; then checked again,
        # as it may have been archived (with the entity it was linked to) since.
        target.lock!
        @legal_entity.lock!
        if @legal_entity.archived?
          @legal_entity.errors.add(:base, "This managed legal entity was archived in the meantime.")
          raise ActiveRecord::RecordInvalid, @legal_entity
        end

        replace_managed_legal_entity!(@legal_entity, tax_legal_entity: target)
      end

      redirect_to legal_entity_path(new_le), flash: { success: "Archived the old managed legal entity and replaced it with one linked to #{target.name}. To move a payment that already went out under the old link, use the admin tools on the archived entity." }
    rescue ActiveRecord::RecordInvalid => e
      redirect_to legal_entity_path(@legal_entity), flash: { error: e.record.errors.full_messages.to_sentence }
    end

    # Moves a payment that went out under an archived managed entity onto the
    # managed entity that replaced it, for when it was sent under the wrong one:
    # it's then reported with the replacement's tax information instead.
    def move_payment
      unless @legal_entity.managed? && @legal_entity.archived?
        return redirect_to legal_entity_path(@legal_entity), flash: { error: "Payments can only be moved off an archived managed legal entity." }
      end

      payment = @legal_entity.payments.successful_or_sent.find_by_hashid(params[:payment_id])
      destination = @legal_entity.sibling_managed_legal_entities.find_by_hashid(params[:destination_legal_entity_id])
      destination_payee = destination&.managed_payee

      if payment.nil? || destination_payee.nil? || destination_payee.archived?
        return redirect_to legal_entity_path(@legal_entity), flash: { error: "Choose a sent payment and the managed legal entity that replaced this one." }
      end

      payment.with_lock do
        payment.payee = destination_payee
        # Whether it needs a tax form depends on the entity type it's reported under.
        payment.update_requires_tax_form
      end

      redirect_to legal_entity_path(@legal_entity), flash: { success: "Moved the payment for \"#{payment.purpose}\" to #{destination.name}." }
    end

    private

    def set_legal_entity
      @legal_entity = LegalEntity.find_by_hashid!(params[:id])
    end

    def require_admin
      return if admin_signed_in?

      redirect_to root_path, flash: { error: "Only admins can do that." }
    end

  end
end
