# frozen_string_literal: true

module Tax
  class FormsController < ApplicationController
    before_action :set_form, only: [:show, :electronic_consent, :update_electronic_consent, :completed, :discard, :download]
    before_action(only: [:show, :completed, :download]) { redirect_to legal_entity_path(@legal_entity) if @form.discarded? }

    def show
      authorize! @form

      @form.sync_with_taxbandits

      if @form.completed?
        flash[:success] = "This form has been completed"

        if pending_payroll_position.present? && pending_payroll_position.payee.legal_entity.payable?
          redirect_to onboarding_payroll_position_path(pending_payroll_position)
        else
          redirect_to legal_entity_path(legal_entity_after_form)
          return
        end
      end
    end

    def create
      @legal_entity = LegalEntity.find_by_hashid!(params[:legal_entity_id])
      authorize! @legal_entity, with: Tax::FormPolicy

      # Payees file on the entity they link, never on the managed entity.
      if @legal_entity.managed?
        payee = @legal_entity.managed_payee

        if @legal_entity.linked_tax_legal_entity?
          redirect_to legal_entity_path(@legal_entity.tax_legal_entity)
        elsif payee.present?
          redirect_to choose_legal_entity_payee_path(payee)
        else
          redirect_to legal_entity_path(@legal_entity)
        end
        return
      end

      if @legal_entity.mismatched_tax_form.present? || @legal_entity.entity_type_mismatched_tax_form.present?
        flash[:error] = "Pick an option before starting a new tax form"
        redirect_to legal_entity_path(@legal_entity)
        return
      end

      # We want to make sure that if someone's every submitted a tax form to us,
      # even if it is not required (such as with imported forms), we allow them
      # to update their tax information
      unless @legal_entity.tax_form_required? || @legal_entity.completed_tax_form?
        flash[:error] = "You don't need to submit a tax form right now"
        redirect_to legal_entity_path(@legal_entity)
        return
      end

      # Tax info decides who gets reported to the IRS for a payment, so confirm
      # it's really the user before letting them file or replace it.
      return unless enforce_sudo_mode

      tax_form = @legal_entity.tax_forms.create!(external_service: :taxbandits)
      tax_form.send!

      redirect_to tax_form_path(tax_form)
    end

    def electronic_consent
      authorize! @form
    end

    def update_electronic_consent
      authorize! @form

      @legal_entity.record_electronic_consent!(params[:electronic_consent] == "true")

      redirect_to_next_step
    end

    def completed
      authorize! @form

      @form.sync_with_taxbandits

      if @form.completed?
        if @legal_entity.effective_electronic_consent.nil?
          redirect_to electronic_consent_tax_form_path(@form)
        else
          redirect_to_next_step
        end
      end
    end

    def discard
      authorize! @form

      @form.mark_discarded!

      redirect_to legal_entity_path(@form.legal_entity)
    end

    def download
      authorize! @form

      content = @form.pdf_content

      if content.nil?
        flash[:error] = "This form has not yet been completed"
        redirect_back_or_to legal_entity_path(@form.legal_entity)
      else
        send_data content, filename: "#{@form.form_type}.pdf", type: "application/pdf", disposition: "attachment"
      end
    end

    private

    def redirect_to_next_step
      if pending_payroll_position.present? && pending_payroll_position.payee.legal_entity.payable?
        redirect_to onboarding_payroll_position_path(pending_payroll_position)
      else
        redirect_to legal_entity_path(legal_entity_after_form)
      end
    end

    # If the form was only needed by a linked managed entity, go to that one.
    def legal_entity_after_form
      le = @form.legal_entity
      return le if le.tax_form_required_by_own_payments?

      own_linked_managed_legal_entities.find(&:tax_form_required_by_own_payments?) || le
    end

    # A business can have several owners, and each is paid through their own
    # managed entities. Only send the current user to the ones paying them, which
    # are the ones they can open (LegalEntityPolicy#member?).
    def own_linked_managed_legal_entities
      @own_linked_managed_legal_entities ||= @form.legal_entity.linked_managed_legal_entities.not_archived.select do |le|
        le.managed_recipient_email == current_user.email
      end
    end

    def set_form
      @form = Tax::Form.find_by_hashid!(params[:id])
      @legal_entity = @form.legal_entity
    end

    def pending_payroll_position
      return @pending_payroll_position if defined?(@pending_payroll_position)

      # On a linked managed entity, only positions paying the current user, as
      # Payroll::PositionPolicy#onboarding? checks the payee's email there.
      onboarding = Payroll::Position.onboarding.joins(:payee)
      own = onboarding.where(payees: { legal_entity_id: @form.legal_entity.id })
      linked = onboarding.where(payees: { legal_entity_id: own_linked_managed_legal_entities.map(&:id), email: current_user.email })

      @pending_payroll_position = own.or(linked).order(:created_at).last
    end

  end
end
