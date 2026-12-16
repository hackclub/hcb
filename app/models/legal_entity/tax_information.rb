# frozen_string_literal: true

class LegalEntity
  # A linked managed entity uses its linked entity's tax information. Each reader
  # is written as a private own_<reader>, and TAX_READERS generates a public
  # <reader> that answers from #tax_entity.
  module TaxInformation
    extend ActiveSupport::Concern

    TAX_READERS = %i[
      tax_forms
      latest_tax_form
      latest_completed_tax_form
      latest_usable_tax_form
      mismatched_tax_form
      entity_type_mismatched_tax_form
      requires_tax_verification?
    ].freeze

    included do
      has_many :own_tax_forms, class_name: "Tax::Form", inverse_of: :legal_entity
      has_one :own_latest_tax_form, -> { where.not(aasm_state: :discarded).order(completed_at: :desc, created_at: :desc) }, inverse_of: :legal_entity, class_name: "Tax::Form"
      private :own_tax_forms, :own_latest_tax_form

      TAX_READERS.each do |reader|
        own = :"own_#{reader}"
        raise "#{name}##{own} isn't defined" unless private_method_defined?(own)

        define_method(reader) { tax_entity.__send__(own) }
      end
    end

    def tax_entity
      tax_legal_entity || self
    end

    def linked_tax_legal_entity?
      tax_legal_entity_id.present?
    end

    def tax_identification_number = Tax::IdentificationNumber.new(tin_hash: tax_entity.tin_hash, legal_entity: tax_entity)

    # Whether tax info has ever been completed. Distinct from latest_tax_form, which
    # a freshly started (still pending) form outranks, so it must drive the UI's
    # "you're set up" state or starting a new form would look like losing the old one.
    def completed_tax_form?
      latest_completed_tax_form.present?
    end

    # The answer that applies to this entity's tax forms: the linked entity's, for a
    # linked managed entity. electronic_consent and electronic_consent_at are left
    # as plain column readers, so that they agree with the writers, where(...) and
    # *_changed?. Use these to read the answer that applies.
    def effective_electronic_consent = tax_entity.electronic_consent

    def effective_electronic_consent_at = tax_entity.electronic_consent_at

    # Forms 1099 are furnished as pages on HCB, so consenting on HCB itself
    # demonstrates the recipient can access them, as IRS Publication 1179 requires.
    # We record the time along with when they consented/refused so we know
    # who hasn't seen the page yet. If electronic_consent is null, they haven't
    # said yes or no yet.
    def record_electronic_consent!(consented)
      tax_entity.update!(electronic_consent: consented, electronic_consent_at: Time.current)
    end

    # Carries an answer given on this managed entity over to `target`, unless
    # `target` already has one.
    def hand_over_electronic_consent!(target)
      return if electronic_consent.nil? || !target.electronic_consent.nil?

      target.update!(electronic_consent:, electronic_consent_at:)
    end

    private

    def own_requires_tax_verification?
      form = own_latest_completed_tax_form
      form&.form_type == "W9" && tax_identification_number.predicted_to_be_over_threshold?
    end

    def own_latest_completed_tax_form
      @own_latest_completed_tax_form ||= own_tax_forms.completed.order(completed_at: :desc, created_at: :desc).first
    end

    def own_latest_usable_tax_form
      @own_latest_usable_tax_form ||= own_tax_forms.completed.where(tin_hash:).order(completed_at: :desc, created_at: :desc).first
    end

    # A completed form whose TIN is not the TIN this entity is already identified by.
    # Only forms that actually carry a fingerprint can mismatch: a pending form, a
    # failed one, and every form that predates TIN import all have a nil tin_hash,
    # and treating those as a mismatch would make the entity unpayable for no reason.
    def own_mismatched_tax_form
      return nil if tin_hash.nil?

      @own_mismatched_tax_form ||= own_tax_forms.not_discarded
                                                .completed
                                                .where.not(tin_hash: [nil, tin_hash])
                                                .order(completed_at: :desc, created_at: :desc)
                                                .first
    end

    # A completed, non-discarded form whose entity type disagrees with this entity's.
    # entity_type is fixed when the legal entity is created (a personal LE for a user,
    # a business payee created manually), so a form of the wrong type — a W-8BEN-E
    # filed against a personal legal entity, say — is a filing mistake that can never
    # identify it, and it blocks payability until the payee discards it. Forms that
    # predate entity-type import carry a nil entity_type and are ignored.
    def own_entity_type_mismatched_tax_form
      @own_entity_type_mismatched_tax_form ||= own_tax_forms.not_discarded
                                                            .completed
                                                            .where.not(entity_type: [nil, entity_type])
                                                            .order(completed_at: :desc, created_at: :desc)
                                                            .first
    end

  end

end
