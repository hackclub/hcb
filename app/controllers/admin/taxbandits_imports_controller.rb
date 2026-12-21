# frozen_string_literal: true

module Admin
  # Brings W-9s and W-8s that were sent from TaxBandits directly (not by HCB)
  # onto HCB, one certificate at a time, as a Tax::Form on a legal entity the
  # admin picks. See Tax::TaxbanditsImportService.
  class TaxbanditsImportsController < Admin::BaseController
    # The legal entity picker's value for "create a new business legal entity".
    NEW_LEGAL_ENTITY = "new"

    # Imports create tax forms (and sometimes users and legal entities), so
    # they're limited to admins; auditors only get read access to the admin area.
    before_action :require_admin
    before_action :set_certificate, only: [:new, :create]

    def index
      @status = Tax::TaxbanditsImportService::IMPORTABLE_STATUSES.include?(params[:status]) ? params[:status] : Tax::TaxbanditsImportService::IMPORTABLE_STATUSES.first
      @page_number = [params[:page].to_i, 1].max
      @page = Tax::TaxbanditsImportService.unlinked_certificates(status: @status, page: @page_number)
    rescue Faraday::Error => e
      @error = "Couldn't load certificates from TaxBandits (#{e.class}). Try again in a moment."
    end

    def new
      if (existing = Tax::TaxbanditsImportService.existing_form(@certificate.payee_ref))
        return redirect_to admin_taxbandits_imports_path, flash: { error: "That certificate is already on HCB as #{existing.public_id}." }
      end

      @email_user = User.find_by(email: @certificate.email) if @certificate.email
      @user = params[:user_id].present? ? User.find_by(id: params[:user_id]) : @email_user
      @candidates = Tax::TaxbanditsImportService.legal_entity_candidates(user: @user, kind: @certificate.kind)
    end

    def create
      user = User.find_by(id: params[:user_id]) if params[:user_id].present?
      if params[:user_id].present? && user.nil?
        return redirect_back_to_new(error: "That user no longer exists.")
      end

      new_legal_entity = params[:legal_entity_id] == NEW_LEGAL_ENTITY
      legal_entity = LegalEntity.find_by_hashid(params[:legal_entity_id]) if params[:legal_entity_id].present? && !new_legal_entity
      if params[:legal_entity_id].present? && !new_legal_entity && legal_entity.nil?
        return redirect_back_to_new(user:, error: "That legal entity no longer exists.")
      end

      result = Tax::TaxbanditsImportService.new(
        payee_ref: @certificate.payee_ref,
        user:,
        # Read from TaxBandits, never from the request, so a user can only be
        # created for the email TaxBandits actually has.
        email: (@certificate.email if user.nil?),
        legal_entity:,
        new_legal_entity_name: (params[:new_legal_entity_name].presence || @certificate.name if new_legal_entity)
      ).run

      redirect_to legal_entity_path(result.legal_entity), flash: { success: "Imported #{@certificate.form_type || "the tax form"} #{result.form.public_id} onto #{result.legal_entity.name}." }
    rescue Tax::TaxbanditsImportService::DuplicateError => e
      redirect_to admin_taxbandits_imports_path, flash: { error: "Not imported: #{e.message}." }
    rescue Tax::TaxbanditsImportService::Error, ActiveRecord::RecordInvalid => e
      redirect_back_to_new(user:, error: "Not imported: #{e.message}.")
    end

    private

    def require_admin
      return if allowed_to?(:import_from_taxbandits?, Tax::Form)

      redirect_to root_path, flash: { error: "Only admins can import tax forms." }
    end

    def set_certificate
      @certificate = Tax::TaxbanditsImportService.find_certificate(params[:payee_ref].to_s)

      if @certificate.nil?
        redirect_to admin_taxbandits_imports_path, flash: { error: "TaxBandits has no certificate under that PayeeRef." }
      end
    rescue Faraday::Error => e
      redirect_to admin_taxbandits_imports_path, flash: { error: "Couldn't load that certificate from TaxBandits (#{e.class})." }
    end

    def redirect_back_to_new(error:, user: nil)
      redirect_to new_admin_taxbandits_import_path(payee_ref: @certificate.payee_ref, user_id: user&.id), flash: { error: }
    end

  end
end
