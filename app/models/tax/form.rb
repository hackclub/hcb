# frozen_string_literal: true

# == Schema Information
#
# Table name: tax_forms
#
#  id                             :bigint           not null, primary key
#  aasm_state                     :string           not null
#  address_city                   :string
#  address_country                :string
#  address_line1                  :string
#  address_line2                  :string
#  address_postal_code            :string
#  address_state                  :string
#  completed_at                   :datetime
#  deleted_at                     :datetime
#  entity_type                    :string
#  external_service               :string           not null
#  failed_at                      :datetime
#  form_type                      :string
#  sent_at                        :datetime
#  signing_url_ciphertext         :text
#  source                         :string           default("taxbandits"), not null
#  taxbandits_status              :string
#  taxbandits_tin_matching_status :string
#  tin_hash                       :string
#  tin_type                       :string
#  tin_verified                   :boolean          default(FALSE), not null
#  created_at                     :datetime         not null
#  updated_at                     :datetime         not null
#  external_id                    :string
#  legal_entity_id                :bigint           not null
#
# Indexes
#
#  index_tax_forms_on_legal_entity_id                        (legal_entity_id)
#  index_tax_forms_on_tin_hash                               (tin_hash)
#  index_tax_forms_unique_live_tax1099_tin_hash              (tin_hash) UNIQUE WHERE (((source)::text = 'tax1099'::text) AND ((aasm_state)::text <> 'discarded'::text) AND (deleted_at IS NULL))
#  index_tax_forms_unique_live_taxbandits_lower_external_id  (lower((external_id)::text)) UNIQUE WHERE (((external_service)::text = 'taxbandits'::text) AND ((aasm_state)::text <> 'discarded'::text) AND (deleted_at IS NULL))
#

module Tax
  class Form < ApplicationRecord
    include AASM
    include Hashid::Rails
    include PublicIdentifiable

    class ImportError < StandardError; end

    set_public_id_prefix :tfm
    acts_as_paranoid
    has_paper_trail skip: [:signing_url]

    has_encrypted :signing_url

    belongs_to :legal_entity

    enum :form_type, { W8BEN: "W8BEN", W9: "W9", W8BENE: "W8BENE", W8ECI: "W8ECI", W8IMY: "W8IMY", W8EXP: "W8EXP" }
    enum :entity_type, { person: "person", business: "business", corporation: "corporation" }, prefix: :entity

    # External service describes what service the form is currently linked to
    # Source describes where the data initially came from
    enum :external_service, { manual: "manual", taxbandits: "taxbandits" }, prefix: :sent_with
    # taxbandits_import: sent from TaxBandits directly (not by HCB), then imported
    # by an admin. See Tax::TaxbanditsImportService.
    enum :source, { taxbandits: "taxbandits", tax1099: "tax1099", manual: "manual", taxbandits_import: "taxbandits_import" }

    # https://developer.taxbandits.com/docs/whcertificate/status/
    enum :taxbandits_status, %w[
      url_generated
      order_created
      scheduled
      sent
      opened
      completed
      awaiting_tin_certificate
      completed_and_tin_match_inprogress
      invalid
      bounced
      order_not_created
      expired
    ].index_with(&:itself), prefix: :taxbandits

    enum :taxbandits_tin_matching_status, %w[
      order_created
      success
      failed
    ].index_with(&:itself), prefix: :taxbandits_tin_match

    scope :not_discarded, -> { where.not(aasm_state: :discarded) }

    validate :tin_hash_cannot_change, on: :update
    validate :legal_entity_can_hold_form, if: :will_save_change_to_legal_entity_id?

    after_update if: -> {
      taxbandits_status_previously_changed?(to: :completed) ||
        taxbandits_status_previously_changed?(to: :completed_and_tin_match_inprogress)
    } do
      mark_completed! if may_mark_completed?
    end

    # tin_verified is what payability reads (LegalEntity#pending_payable_requirements).
    # For a form collected through TaxBandits it follows TaxBandits' TIN match.
    # Tax1099 imports are never TIN-matched, so their status never changes:
    # Tax1099ImportService sets tin_verified from the admin's answer when it
    # creates them, without going through the match-status emails below.
    before_save if: :will_save_change_to_taxbandits_tin_matching_status? do
      self.tin_verified = taxbandits_tin_match_success?
    end

    after_update if: -> { taxbandits_tin_matching_status_previously_changed?(to: :success) } do
      Tax::FormMailer.with(form: self).verified.deliver_later if legal_entity.requires_tax_verification?

      legal_entity.refresh_pending_contractors_payments!
    end

    after_update if: -> { taxbandits_tin_matching_status_previously_changed?(to: :failed) } do
      Tax::FormMailer.with(form: self).verification_failed.deliver_later if legal_entity.requires_tax_verification?
    end

    after_update if: -> { tin_hash_previously_changed?(from: nil) } do
      adopt_tin_hash_on_legal_entity!
    end

    aasm timestamps: true do
      state :pending, initial: true
      state :sent # Request sent to TaxBandits, not necessarily email sent
      state :completed
      state :failed # Failed to create document / send email
      state :discarded

      event :mark_sent do
        transitions from: :pending, to: :sent
      end

      event :mark_completed do
        transitions from: :sent, to: :completed
        after do
          import_taxbandits_data if sent_with_taxbandits?

          Tax::FormMailer.with(form: self).completed.deliver_later
          legal_entity.refresh_pending_contractors_payments!
        end
      end

      event :mark_failed do
        transitions from: :sent, to: :failed
      end

      event :mark_discarded do
        transitions from: [:pending, :sent, :completed], to: :discarded
      end
    end

    def send!
      raise ArgumentError, "can only send tax forms when pending" unless pending? && external_id.blank?

      case external_service
      when "taxbandits"
        send_using_taxbandits!
      when "manual"
        Rails.logger.info("[Tax::Form] NO-OP: skipping because the external service is 'manual'.")
      else
        raise ArgumentError, "Unable to send tax form using unknown external service (#{external_service})"
      end

      mark_sent!
    end

    # Gives the legal entity this form's TIN identity, if it has none yet. Runs
    # when a form's tin_hash is first set; Tax1099ImportService, which creates
    # its forms with a tin_hash already set, calls it once TaxBandits has
    # accepted the form, so a TIN TaxBandits rejects never reaches the entity.
    def adopt_tin_hash_on_legal_entity!
      return if tin_hash.nil?

      # Locked: a legal entity's TIN can never change once set, and two forms
      # completing concurrently would otherwise both see a nil hash and race.
      #
      # A form whose entity type disagrees with the legal entity's is a filing
      # mistake (e.g. a W-8BEN-E against a personal LE); it must not claim the
      # entity's TIN identity. Left un-adopted, entity_type_mismatched_tax_form
      # flags it and the payee is prompted to discard it.
      legal_entity.with_lock do
        if legal_entity.tin_hash.nil? && entity_type == legal_entity.entity_type
          legal_entity.update!(tin_hash:)
        end
      end
    end

    # The PayeeRef TaxBandits knows this form's certificate by, which is what
    # every TaxBandits lookup (and the webhook) keys on. Stored in external_id.
    # New certificates are created under #generate_taxbandits_payee_ref; older ones are
    # under the form's public_id (or, before #14242, its legal entity's). nil until
    # the form is linked to a certificate.
    def taxbandits_payee_ref
      external_id if sent_with_taxbandits?
    end

    # The PayeeRef to create this form's certificate under. TaxBandits ignores
    # case in PayeeRefs, so public_id can't be used: two that differ only by case
    # would share a certificate. Named after TaxBandits' WhCertificate, its term
    # for a W-8 or W-9.
    #
    # Only for creating a certificate. To look one up, use #taxbandits_payee_ref.
    def generate_taxbandits_payee_ref
      raise ArgumentError, "can't create a PayeeRef for an unsaved tax form" if id.nil?

      "whcert_#{id}"
    end

    def sync_with_taxbandits
      return if discarded?

      # A manually entered form has no certificate at TaxBandits to sync against.
      return if taxbandits_payee_ref.blank?

      submission = begin
        remote_taxbandits_submission
      rescue
        nil
      end

      form_status = nil
      tin_match_status = nil

      if submission.present?
        form_status, tin_match_status = self.class.statuses_from_taxbandits_submission(submission)
      else
        status_response = TaxbanditsService.get_status(taxbandits_payee_ref)
        return if status_response.nil?

        form_status = status_response["FormStatus"]
        tin_match_status = status_response["TINMatching"]&.[]("Status")
      end

      update!(
        taxbandits_status: form_status.downcase,
        taxbandits_tin_matching_status: tin_match_status&.downcase
      )
    end

    # Fills in a new form from a submission that Tax::TaxbanditsImportService
    # fetched. Returns false when TaxBandits has no form data for it yet.
    def assign_taxbandits_submission(submission)
      attributes = taxbandits_submission_attributes(submission)
      return false if attributes.nil?

      assign_attributes(attributes)
      true
    end

    # Only the last four digits, and only ever shown to the payee themselves.
    # Read from TaxBandits' List endpoint (which masks the TIN for us) so that HCB
    # never stores even a partial TIN.
    #
    # A manually entered form has no TaxBandits certificate to read from, so it has
    # no maskable TIN. Callers must handle nil.
    def masked_tin
      return nil if taxbandits_payee_ref.blank?
      return @masked_tin if defined?(@masked_tin)

      @masked_tin = begin
        entry = TaxbanditsService.get_list_entry(taxbandits_payee_ref)
        tin = entry&.[]("TIN")

        if tin.present? && tin.count("Xx") >= 3
          # TaxBandits usually masks the TIN for us; trust it if it's actually masked
          tin
        else
          # Otherwise (an unmasked TIN, or only an FTIN is available), mask it ourselves
          raw = tin.presence || entry&.[]("FTIN")

          if raw.blank?
            nil
          elsif raw.length <= 4
            "X" * raw.length
          else
            raw.slice(-4, 4).rjust(raw.length, "X")
          end
        end
      end
    end

    def signing_url_uid
      return nil if signing_url.nil?

      url = URI.parse(signing_url)
      queries = CGI.parse(url.query)

      queries["whid"].first
    end

    # Returns the raw bytes of the completed form PDF.
    # This should only be used in Tax::FormsController#download.
    def pdf_content
      return nil if discarded?

      submission = begin
        remote_taxbandits_submission
      rescue
        nil
      end

      return nil if submission.nil?

      self.class.taxbandits_pdf(submission)
    end

    class << self
      # [form status, TIN matching status] from a WhCertificate/Get submission,
      # as TaxBandits spells them (e.g. "COMPLETED", "SUCCESS").
      def statuses_from_taxbandits_submission(submission)
        form_hash = submission[TaxbanditsService::TAXBANDITS_FORM_DATA_KEYS[submission["FormType"]]] || {}

        [form_hash["#{submission["FormType"].to_s[4..]}Status"], form_hash["TINMatching"]&.[]("Status")]
      end

      # The PDF TaxBandits generated for a submission, or nil if there isn't one yet.
      def taxbandits_pdf(submission)
        submission_form_type = submission["FormType"]
        pdf_url = submission[TaxbanditsService::TAXBANDITS_FORM_DATA_KEYS[submission_form_type]]["PdfUrl"]

        return nil if pdf_url.blank?

        object_key = URI.parse(pdf_url).path.delete_prefix("/")

        taxbandits_s3_bucket.object(object_key).get(
          sse_customer_algorithm: "AES256",
          sse_customer_key: Base64.strict_decode64(Credentials.fetch(:TAXBANDITS, :PDF_KEY))
        ).body.read
      end

      private

      def taxbandits_s3_bucket
        Aws::S3::Resource.new(
          region: "us-east-1",
          credentials: Aws::Credentials.new(
            Credentials.fetch(:TAXBANDITS, :S3_ACCESS_KEY_ID),
            Credentials.fetch(:TAXBANDITS, :S3_SECRET_ACCESS_KEY)
          )
        ).bucket(Credentials.fetch(:TAXBANDITS, :S3_BUCKET))
      end

    end

    private

    # WhCertificate/Get returns the payee's full, unmasked TIN. Nothing outside
    # import_taxbandits_data may call it, and what it derives (entity type, TIN
    # type, address) is persisted so that no page render ever needs it again.
    def remote_taxbandits_submission
      return nil if taxbandits_payee_ref.blank?

      TaxbanditsService.get_submission(taxbandits_payee_ref)
    end

    def tin_hash_cannot_change
      if tin_hash_changed? && tin_hash_was.present?
        errors.add(:tin_hash, "cannot change once set")
      end
    end

    # Managed entities only hold forms their organization entered, and linked
    # ones hold none.
    def legal_entity_can_hold_form
      return if legal_entity.nil? || !legal_entity.managed?

      if legal_entity.linked_tax_legal_entity?
        errors.add(:legal_entity, "takes its tax information from another legal entity")
        return
      end

      return if manual?

      errors.add(:legal_entity, "is managed, so it can only hold tax forms entered by its organization")
    end

    def send_using_taxbandits!
      payee_ref = generate_taxbandits_payee_ref
      response = TaxbanditsService.create_whcertificate(id: payee_ref, name: legal_entity.name)

      # TaxBandits (and its webhooks) will know the certificate by the PayeeRef
      # it was created under.
      update!(external_service: :taxbandits, signing_url: response["Url"], external_id: payee_ref)
      sync_with_taxbandits
    end

    def import_taxbandits_data
      submission = remote_taxbandits_submission
      return if submission.nil?

      attributes = taxbandits_submission_attributes(submission)
      update!(attributes) if attributes
    rescue => e
      # See #taxbandits_submission_attributes: nothing from the error may reach
      # a log, so only its class is kept.
      raise ImportError, "failed to import TaxBandits data for #{public_id} (#{e.class})", cause: nil
    end

    # The attributes HCB keeps from a TaxBandits submission (form and entity
    # type, a fingerprint of the TIN, and the address), or nil if it has no form
    # data yet. The submission carries the full, unmasked TIN, and must never be
    # kept or logged.
    def taxbandits_submission_attributes(submission)
      submission_form_type = submission["FormType"]
      form_data = submission.dig(TaxbanditsService::TAXBANDITS_FORM_DATA_KEYS[submission_form_type], "FormData")

      return if form_data.blank?

      # These different address field names come from different
      # object shapes depending on the type of tax form
      address = case submission_form_type
                when "FormW9"
                  form_data["Address"]
                when "FormW8BEN", "FormW8ECI"
                  form_data["MailAdd"]
                when "FormW8BENE", "FormW8IMY", "FormW8EXP"
                  form_data.dig("Part1", "MailAdd")
                end

      return if address.blank?

      us_tin, foreign_tin = submission_tins(submission_form_type, form_data)

      entity_type = entity_type_from(submission_form_type, form_data)
      tin, tin_type, country = identify_tin(us_tin, foreign_tin, entity_type, submission_form_type, form_data)

      # Only fingerprint when we have both a TIN and the space it belongs to. A
      # foreign filer whose country of residence we can't determine is left with a
      # nil hash (un-deduped, same as a TIN-less W-8) rather than fingerprinted into
      # a guessed bucket, which would risk merging two unrelated taxpayers.
      tin_hash = if tin.present? && country.present?
                   Tax::IdentificationNumber::Hasher.hash_tin(tin, tin_type:, country:)
                 end

      {
        form_type: submission_form_type[4..],
        entity_type:,
        tin_type:,
        tin_hash:,
        address_line1: address["Address1"],
        address_line2: address["Address2"],
        address_city: address["City"],
        address_state: address["State"] || address["ProvinceOrStateNm"],
        address_postal_code: address["PostalCd"] || address["ZipCd"],
        address_country: address["Country"]
      }
    rescue => e
      # The raw submission, form_data, and TIN are all in scope here, so a raised
      # error's message/backtrace/cause could carry an SSN. Sever the cause and
      # re-raise something that names only the form (never the PII), so nothing
      # sensitive can reach Rails logs or AppSignal. cause: nil mirrors the same
      # defense in Tax::IdentificationNumber::Hasher#hash_tin.
      raise ImportError, "failed to import TaxBandits data for #{public_id} (#{e.class})", cause: nil
    end

    def submission_tins(submission_form_type, form_data)
      case submission_form_type
      when "FormW9"
        [form_data["TIN"], nil]
      when "FormW8BEN"
        [form_data["USTIN"], form_data["ForeignTIN"]]
      when "FormW8ECI"
        [form_data["TIN"], form_data["ForeignTIN"]]
      when "FormW8BENE", "FormW8IMY", "FormW8EXP"
        [form_data.dig("Part1", "USTIN"), form_data.dig("Part1", "ForeignTIN")]
      else
        [nil, nil]
      end
    end

    def entity_type_from(submission_form_type, form_data)
      case submission_form_type
      when "FormW9"
        if form_data["FederalTaxClassification"]&.downcase&.include?("corporation")
          :corporation
        elsif ["SSN", "ITIN"].include? form_data["TINType"].to_s.strip.upcase
          :person
        else
          :business
        end
      when "FormW8BEN"
        :person
      when "FormW8ECI"
        form_data["EntityType"] == "INDIVIDUAL" ? :person : :business
      when "FormW8BENE", "FormW8IMY", "FormW8EXP"
        :business
      else
        raise ArgumentError, "unknown tax form type #{submission_form_type}"
      end
    end

    # A US TIN is preferred over a foreign one: it is what the IRS reports against,
    # and it is the only identifier that lets us recognise the same taxpayer across
    # a W-9 and a W-8. The namespace has to describe the *TIN*, not the form, or the
    # same person filing both would fingerprint to two different taxpayers.
    def identify_tin(us_tin, foreign_tin, entity_type, submission_form_type, form_data)
      if us_tin.present?
        [us_tin, Tax::IdentificationNumber::Hasher.tin_type_for(entity_type:), "US"]
      else
        # A foreign TIN is only unique within its issuing country, so the country of
        # tax residence is part of the taxpayer's identity here. It must be the
        # permanent-residence country, never the mailing address, which can change
        # between filings and would split one taxpayer across two fingerprints.
        [foreign_tin,
         Tax::IdentificationNumber::Hasher.tin_type_for(entity_type:, foreign: true),
         residence_country_for(submission_form_type, form_data)]
      end
    end

    # The country whose tax authority issued the foreign TIN. Read from the W-8's
    # permanent-residence / country-of-organization fields, falling back through the
    # plausible TaxBandits key names. Returns nil (rather than a guess) when none is
    # present, so the caller skips fingerprinting instead of bucketing by mail.
    def residence_country_for(submission_form_type, form_data)
      candidates = case submission_form_type
                   when "FormW8BEN", "FormW8ECI"
                     [form_data.dig("PermanentAddress", "Country"),
                      form_data.dig("PermanentAdd", "Country"),
                      form_data["CitizenOfCountry"],
                      form_data["Country"]]
                   when "FormW8BENE", "FormW8IMY", "FormW8EXP"
                     [form_data.dig("Part1", "PermanentAdd", "Country"),
                      form_data.dig("Part1", "PermanentAddress", "Country"),
                      form_data.dig("Part1", "CountryOfOrganization"),
                      form_data.dig("Part1", "Country")]
                   else
                     []
                   end

      candidates.map { |value| value.to_s.strip.presence }.compact.first
    end

  end
end
