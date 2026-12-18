# frozen_string_literal: true

module Admin
  class LegalEntitiesController < Admin::BaseController
    include MigratesLegalEntityPayees

    before_action :require_admin, only: [:link_tax_legal_entity, :relink, :move_payment]
    before_action :set_legal_entity, only: [:link_tax_legal_entity, :relink, :move_payment]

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

      @needs_tax_link = params[:needs_tax_link] == "1"
      relation = relation.needs_tax_link if @needs_tax_link

      @legal_entities = relation.order(created_at: :desc).page(@page).per(@per)
    end

    # Links an unlinked managed entity, typically one the payee import couldn't
    # link with certainty (see LegalEntity.needs_tax_link).
    def link_tax_legal_entity
      unless @legal_entity.can_link_tax_legal_entity?
        return redirect_back_or_to legal_entity_path(@legal_entity), flash: { error: "Only an active managed legal entity that isn't linked yet can be linked." }
      end

      # Linking would spread the ban onto the recipient's own entity.
      if @legal_entity.tin_banned?
        return redirect_back_or_to legal_entity_path(@legal_entity), flash: { error: "This managed legal entity is banned." }
      end

      target = @legal_entity.managed_recipient_legal_entities.find_by_hashid(params[:tax_legal_entity_id])

      if target.nil?
        return redirect_back_or_to legal_entity_path(@legal_entity), flash: { error: "Choose one of the recipient's active legal entities." }
      end

      if target.tin_banned?
        return redirect_back_or_to legal_entity_path(@legal_entity), flash: { error: "That legal entity is banned." }
      end

      linked_le = link_or_replace_managed_legal_entity!(@legal_entity, tax_legal_entity: target)

      redirect_back_or_to legal_entity_path(linked_le), flash: { success: "Linked #{linked_le.name} to #{target.name.presence || target.display_name}." }
    rescue ActiveRecord::RecordInvalid => e
      redirect_back_or_to legal_entity_path(@legal_entity), flash: { error: e.record.errors.full_messages.to_sentence }
    end

    # Links are fixed, so relinking archives the managed entity and replaces it
    # with one linked to the chosen entity. Sent payments stay on the old one.
    def relink
      unless @legal_entity.managed? && @legal_entity.linked_tax_legal_entity? && !@legal_entity.archived?
        return redirect_to legal_entity_path(@legal_entity), flash: { error: "Only an active managed legal entity that's already linked can be relinked." }
      end

      target = @legal_entity.managed_recipient_legal_entities.find_by_hashid(params[:tax_legal_entity_id])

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
        # Same lock order as LegalEntity#link_tax_legal_entity!.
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

    # Moves a sent payment from an archived managed entity onto its replacement.
    def move_payment
      unless @legal_entity.managed? && @legal_entity.archived?
        return redirect_to legal_entity_path(@legal_entity), flash: { error: "Payments can only be moved off an archived managed legal entity." }
      end

      payment = @legal_entity.payments.successful_or_sent.find_by_hashid(params[:payment_id])
      destination = @legal_entity.current_replacement
      destination = nil unless destination&.hashid == params[:destination_legal_entity_id]
      destination_payee = destination&.managed_payee

      if payment.nil? || destination_payee.nil? || destination_payee.archived?
        return redirect_to legal_entity_path(@legal_entity), flash: { error: "Choose a sent payment and the managed legal entity that replaced this one." }
      end

      payment.with_lock do
        payment.payee = destination_payee
        payment.update_requires_tax_form
      end

      redirect_to legal_entity_path(@legal_entity), flash: { success: "Moved the payment for \"#{payment.purpose}\" to #{destination.name}." }
    rescue ActiveRecord::RecordInvalid => e
      redirect_to legal_entity_path(@legal_entity), flash: { error: e.record.errors.full_messages.to_sentence }
    end

    private

    # The admin area is open to auditors (read-only); relinking and moving
    # payments change data.
    def require_admin
      return if allowed_to?(:relink_managed_legal_entities?, LegalEntity)

      redirect_to root_path, flash: { error: "Only admins can do that." }
    end

    def set_legal_entity
      @legal_entity = LegalEntity.find_by_hashid!(params[:id])
    end

  end
end
