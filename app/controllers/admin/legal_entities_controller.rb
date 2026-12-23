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
      target = nil

      # A new entity is rolled back with the link if linking is refused.
      linked_le = ActiveRecord::Base.transaction do
        target = params[:new_tax_legal_entity] == "1" ? create_recipient_business! : chosen_recipient_legal_entity
        link_managed_legal_entity!(@legal_entity, tax_legal_entity: target)
      end

      linked_to = target.name.presence || target.display_name

      if linked_le == @legal_entity
        redirect_back_or_to legal_entity_path(linked_le), flash: { success: "Linked #{linked_le.name} to #{linked_to}." }
      else
        # Linking would have changed the type or TIN that sent payments went out
        # under, so the entity was replaced instead. Show the one that's linked.
        redirect_to legal_entity_path(linked_le), flash: { success: "Linked #{linked_le.name} to #{linked_to}. The old managed legal entity was archived and replaced by this one. Payments already sent stay on the old one." }
      end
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

    # A business the recipient is paid as but doesn't have on HCB yet. Its tax
    # information comes from a form the recipient fills in on it later.
    def create_recipient_business!
      recipient = @legal_entity.managed_recipient
      name = params[:name].to_s.squish

      refuse_link!(@legal_entity, "The recipient doesn't have an HCB account.") if recipient.nil?
      refuse_link!(@legal_entity, "The recipient is banned.") if @legal_entity.managed_recipient_banned?
      refuse_link!(@legal_entity, "Enter the business's legal name.") if name.blank?
      refuse_link!(@legal_entity, "Choose a business type.") unless params[:entity_type].in?(LegalEntity::RECIPIENT_BUSINESS_TYPES)

      LegalEntity.create!(name:, entity_type: params[:entity_type], users: [recipient])
    end

    def chosen_recipient_legal_entity
      @legal_entity.managed_recipient_legal_entities.find_by_hashid(params[:tax_legal_entity_id]) ||
        refuse_link!(@legal_entity, "Choose one of the recipient's active legal entities.")
    end

  end
end
