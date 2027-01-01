# frozen_string_literal: true

module Maintenance
  # Tax::Form#external_id used to hold a certificate's TaxBandits SubmissionId,
  # and now holds its PayeeRef. This moves every form still holding a
  # SubmissionId over.
  #
  # HCB has created certificates under the form's public_id since #14242, and
  # under its legal entity's public_id before that (#14148), so both are tried.
  # A form's PayeeRef is only written once TaxBandits confirms a certificate
  # under it has the SubmissionId the form holds. Anything else is reported and
  # left alone, to be looked at by hand.
  #
  # Soft-deleted and discarded forms are included, so that every certificate
  # HCB has ever had a form for can be recognised by its PayeeRef.
  class BackfillTaxFormTaxbanditsPayeeRefsTask < MaintenanceTasks::Task
    class Unmatched < StandardError; end

    SUBMISSION_ID_PATTERN = "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"

    def collection
      Tax::Form.with_deleted.sent_with_taxbandits.where("external_id ~ ?", SUBMISSION_ID_PATTERN)
    end

    def process(form)
      submission_id = form.external_id
      payee_ref = candidate_payee_refs(form).find do |ref|
        records = TaxbanditsService.list_whcertificates(payee_ref: ref)["WhcertificateRecords"]
        Array(records).any? { |record| record["SubmissionId"].to_s.casecmp?(submission_id) }
      end

      if payee_ref.nil?
        raise Unmatched, "no certificate at TaxBandits under #{candidate_payee_refs(form).join(" or ")} has submission #{submission_id}"
      end

      # update_all: nothing else about the form is changing, and its validations
      # and callbacks (which may call TaxBandits) shouldn't run. update_columns
      # would skip those too, but raises on soft-deleted forms.
      Tax::Form.with_deleted.where(id: form.id).update_all(external_id: payee_ref)
    rescue Unmatched, ActiveRecord::RecordNotUnique, Faraday::Error => e
      Rails.error.report(e, handled: true, context: { form: form.public_id })
    end

    private

    def candidate_payee_refs(form)
      [form.public_id, LegalEntity.find_by(id: form.legal_entity_id)&.public_id].compact
    end

  end
end
