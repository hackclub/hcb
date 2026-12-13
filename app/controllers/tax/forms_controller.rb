# frozen_string_literal: true

module Tax
  class FormsController < ApplicationController
    before_action :set_form, only: [:show, :electronic_consent, :update_electronic_consent, :completed, :discard, :download]

    def show
      authorize @form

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
      authorize @legal_entity, policy_class: Tax::FormPolicy

      # A managed entity's tax information comes from the payee's own legal
      # entity (see PayeesController#link_tax_legal_entity), so they file there.
      if @legal_entity.managed?
        payee = @legal_entity.payees.not_archived.first || @legal_entity.payees.first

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

      tax_form = @legal_entity.tax_forms.create!(external_service: :taxbandits)
      tax_form.send!

      redirect_to tax_form_path(tax_form)
    end

    def electronic_consent
      authorize @form
    end

    def update_electronic_consent
      authorize @form

      @legal_entity.record_electronic_consent!(params[:electronic_consent] == "true")

      redirect_to_next_step
    end

    def completed
      authorize @form

      @form.sync_with_taxbandits

      if @form.completed?
        if @legal_entity.electronic_consent.nil?
          redirect_to electronic_consent_tax_form_path(@form)
        else
          redirect_to_next_step
        end
      end
    end

    def discard
      authorize @form

      @form.mark_discarded!

      redirect_to legal_entity_path(@form.legal_entity)
    end

    def download
      authorize @form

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

    # The entity the form was filed for, unless it was only filed for the
    # payments of a managed entity linked to it: that entity's page is the one
    # that shows those payments' status (and its payout details are the event's,
    # so the form's own entity would wrongly ask for a payout method).
    def legal_entity_after_form
      le = @form.legal_entity
      return le if le.tax_form_required_by_own_payments?

      le.linked_managed_legal_entities.not_archived.find(&:tax_form_required_by_own_payments?) || le
    end

    def set_form
      @form = Tax::Form.find_by_hashid!(params[:id])
      @legal_entity = @form.legal_entity
    end

    # Includes the positions of managed entities that take their tax information
    # from this form's entity: this form was what they were waiting on.
    def pending_payroll_position
      @pending_payroll_position ||= Payroll::Position.onboarding
                                                     .joins(:payee)
                                                     .where(payees: { legal_entity_id: [@form.legal_entity.id, *@form.legal_entity.linked_managed_legal_entities.not_archived.ids] })
                                                     .order(:created_at)
                                                     .last
    end

  end
end
