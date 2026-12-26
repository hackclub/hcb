# frozen_string_literal: true

module Tax
  # Imports a W-9 or W-8 that was sent from TaxBandits directly (by ops, or
  # bulk-loaded into TaxBandits), rather than by HCB, as a Tax::Form on a legal
  # entity an admin picks. See Admin::TaxbanditsImportsController.
  #
  # Only completed certificates are imported: one still waiting on the payee has
  # no signing URL HCB could show them, so it is left until it's done.
  #
  # The form is recorded as completed without going through mark_completed! or
  # the TIN-match callbacks, so the payee gets none of HCB's tax form emails:
  # they dealt with TaxBandits directly.
  class TaxbanditsImportService
    class Error < StandardError; end
    class ValidationError < Error; end

    class DuplicateError < Error
      attr_reader :existing_form

      def initialize(existing_form)
        @existing_form = existing_form
        super("this certificate is already on HCB as #{existing_form.public_id}")
      end

    end

    IMPORTABLE_STATUSES = %w[COMPLETED COMPLETED_AND_TIN_MATCH_INPROGRESS].freeze

    UNIQUE_EXTERNAL_ID_INDEX = "index_tax_forms_unique_live_taxbandits_external_id"

    PERSON_TIN_TYPES = %w[SSN ITIN ATIN].freeze

    # A certificate as WhCertificate/List describes it. Its TIN (masked by
    # TaxBandits) is deliberately not kept.
    Certificate = Data.define(:payee_ref, :email, :name, :form_type, :status, :tin_type, :requested_at) do
      def self.from_record(record)
        new(
          payee_ref: record["PayeeRef"].presence,
          email: record["Email"].to_s.strip.downcase.presence,
          name: [record["Line1Nm"], record["NmOfIndividual"], record["NmOfOrganization"], record["BusinessNm"],
                 [record["FirstNm"], record["LastNm"]].compact_blank.join(" ")].find(&:present?),
          # TaxBandits spells form types inconsistently ("FormW9", "FORMW9").
          form_type: record["FormType"].to_s.upcase.delete_prefix("FORM").presence,
          status: record["Status"].to_s.upcase.presence,
          tin_type: record["TINType"].to_s.upcase.presence,
          requested_at: parse_time(record["RequestedTs"])
        )
      end

      def self.parse_time(value)
        Time.zone.parse(value.to_s)
      rescue ArgumentError
        nil
      end

      # Which kind of legal entity the form can go on, as far as the listing
      # tells: :person, :entity (a business or corporation), or nil when only
      # the full form says (a W-8ECI, or a W-9 with no TIN type). Whether a
      # W-9 is a business's or a corporation's isn't known until import, and
      # is checked then.
      def kind
        case form_type
        when "W8BEN" then :person
        when "W8BENE", "W8IMY", "W8EXP" then :entity
        when "W9"
          if PERSON_TIN_TYPES.include?(tin_type)
            :person
          elsif tin_type.present?
            :entity
          end
        end
      end

      def importable?
        IMPORTABLE_STATUSES.include?(status)
      end
    end

    Page = Data.define(:certificates, :page, :total_pages, :already_on_hcb_count)

    # One page of TaxBandits' certificates in a status, less the ones HCB
    # already has a form for (including discarded and deleted forms, which were
    # dealt with on purpose).
    def self.unlinked_certificates(status:, page:)
      body = TaxbanditsService.list_whcertificates(status:, page:)
      certificates = Array(body["WhcertificateRecords"]).map { Certificate.from_record(_1) }.select(&:payee_ref)

      on_hcb = Tax::Form.with_deleted.sent_with_taxbandits.where(external_id: certificates.map(&:payee_ref)).pluck(:external_id).to_set

      Page.new(
        certificates: certificates.reject { on_hcb.include?(_1.payee_ref) },
        page: body.dig("Pagination", "Page") || page,
        total_pages: body.dig("Pagination", "TotalPages") || 1,
        already_on_hcb_count: on_hcb.size
      )
    end

    def self.find_certificate(payee_ref)
      return nil if payee_ref.blank?

      record = TaxbanditsService.get_list_entry(payee_ref)
      return nil if record.nil?

      certificate = Certificate.from_record(record)
      certificate if certificate.payee_ref == payee_ref
    end

    # The user's legal entities a certificate of this kind could go on: active,
    # their own (not managed by an organization), and of a matching type.
    def self.legal_entity_candidates(user:, kind:)
      return [] if user.nil?

      scope = user.legal_entities.not_archived.where(managing_event_id: nil)
      scope = case kind
              when :person then scope.where(entity_type: :person)
              when :entity then scope.where(entity_type: [:business, :corporation])
              else scope
              end

      scope.order(:created_at).to_a
    end

    def self.existing_form(payee_ref)
      Tax::Form.sent_with_taxbandits.not_discarded.find_by(external_id: payee_ref)
    end

    Result = Struct.new(:form, :legal_entity, keyword_init: true)

    # payee_ref         — the certificate's PayeeRef at TaxBandits.
    # user              — whose legal entity the form goes on. When nil, the
    #                     user with `email` is used, and created if there's none.
    # email             — the email TaxBandits has for the certificate.
    # legal_entity      — an existing legal entity of the user's to put it on.
    # new_legal_entity_name — instead, create a business legal entity with this
    #                     name (its type comes from the form).
    #
    # With neither, a personal form goes on the user's personal legal entity.
    def initialize(payee_ref:, user: nil, email: nil, legal_entity: nil, new_legal_entity_name: nil)
      @payee_ref = payee_ref.to_s.strip
      @user = user
      @email = email.to_s.strip.downcase.presence
      @legal_entity = legal_entity
      @new_legal_entity_name = new_legal_entity_name.to_s.strip.presence
    end

    def run
      raise ValidationError, "choose a TaxBandits certificate to import" if @payee_ref.blank?
      raise ValidationError, "choose a user, or import with the certificate's email" if @user.nil? && @email.nil?
      raise ValidationError, "choose a legal entity, or create a new one, not both" if @legal_entity && @new_legal_entity_name

      if (duplicate = self.class.existing_form(@payee_ref))
        raise DuplicateError, duplicate
      end

      # Fetched before anything is written, so a slow TaxBandits doesn't hold a
      # transaction open.
      form = build_form

      ActiveRecord::Base.transaction do
        form.legal_entity = resolve_legal_entity!(form)
        form.save!
        form.adopt_tin_hash_on_legal_entity!
      end

      # The import has succeeded; see Tax1099ImportService#run.
      begin
        form.legal_entity.refresh_pending_contractors_payments!
      rescue => e
        Rails.error.report(e, handled: true, context: { form: form.public_id })
      end

      Result.new(form:, legal_entity: form.legal_entity)
    rescue ActiveRecord::RecordNotUnique => e
      raise unless e.message.include?(UNIQUE_EXTERNAL_ID_INDEX)

      # Lost a race to a concurrent import of the same certificate.
      duplicate = self.class.existing_form(@payee_ref)
      raise duplicate ? DuplicateError.new(duplicate) : ValidationError.new("this certificate is already on HCB")
    end

    private

    def build_form
      submission = begin
        TaxbanditsService.get_submission(@payee_ref)
      rescue Faraday::Error => e
        raise Error, "couldn't fetch PayeeRef #{@payee_ref} from TaxBandits (#{e.class})", cause: nil
      end
      raise ValidationError, "TaxBandits has no certificate under PayeeRef #{@payee_ref}" if submission.blank? || submission["FormType"].blank?

      form_status, tin_match_status = Tax::Form.statuses_from_taxbandits_submission(submission)
      unless IMPORTABLE_STATUSES.include?(form_status.to_s.upcase)
        raise ValidationError, "only completed certificates can be imported (this one is #{form_status.to_s.humanize(capitalize: false).presence || "of unknown status"})"
      end

      completed_at = status_timestamp(submission) || Time.current

      form = Tax::Form.new(
        external_service: :taxbandits,
        source: :taxbandits_import,
        external_id: @payee_ref,
        aasm_state: "completed",
        sent_at: completed_at,
        completed_at:,
        taxbandits_status: form_status.downcase,
        # Sets tin_verified (see Tax::Form's before_save). Being a create, none
        # of the TIN-match emails go out.
        taxbandits_tin_matching_status: tin_match_status&.downcase
      )

      begin
        raise ValidationError, "TaxBandits has no form data for this certificate yet" unless form.assign_taxbandits_submission(submission)
      rescue Tax::Form::ImportError => e
        # Its message names only the error's class; see Tax::Form#taxbandits_submission_attributes.
        raise Error, "couldn't read this certificate's form data (#{e.message})", cause: nil
      end

      form
    end

    def status_timestamp(submission)
      form_hash = submission[TaxbanditsService::TAXBANDITS_FORM_DATA_KEYS[submission["FormType"]]] || {}
      Certificate.parse_time(form_hash["StatusTs"])
    end

    def resolve_legal_entity!(form)
      user = @user || User.find_or_create_by!(email: @email)

      legal_entity = if @legal_entity
                       chosen_legal_entity!(user, form)
                     elsif @new_legal_entity_name
                       raise ValidationError, "a personal form goes on the user's personal legal entity, not a new business" if form.entity_person?

                       LegalEntity.create!(name: @new_legal_entity_name, entity_type: form.entity_type, users: [user])
                     elsif form.entity_person?
                       self.class.legal_entity_candidates(user:, kind: :person).first ||
                         raise(ValidationError, "#{user.email} has no active personal legal entity to put this form on")
                     else
                       raise ValidationError, "choose one of #{user.email}'s legal entities, or create a new business for this #{form.entity_type} form"
                     end

      if form.tin_hash.present? && Tax::IdentificationNumber.new(tin_hash: form.tin_hash).banned?
        raise ValidationError, "this form's TIN belongs to a banned legal entity"
      end

      legal_entity
    end

    def chosen_legal_entity!(user, form)
      # Guards against a stale or hand-edited id pointing at someone else's entity.
      unless self.class.legal_entity_candidates(user:, kind: nil).include?(@legal_entity)
        raise ValidationError, "#{@legal_entity.name} isn't one of #{user.email}'s active, unmanaged legal entities"
      end

      # A form of another entity type never gives the entity its TIN and leaves
      # the payee unpayable (LegalEntity#entity_type_mismatched_tax_form).
      if @legal_entity.entity_type != form.entity_type
        raise ValidationError, "this is a #{form.entity_type} #{form.form_type}, but #{@legal_entity.name} is a #{@legal_entity.entity_type&.humanize(capitalize: false) || "untyped"} legal entity"
      end

      # A legal entity's TIN never changes once set, so a form with another TIN
      # would never identify it (LegalEntity#mismatched_tax_form).
      if @legal_entity.tin_hash.present? && form.tin_hash.present? && @legal_entity.tin_hash != form.tin_hash
        raise ValidationError, "this form's TIN doesn't match the TIN already on #{@legal_entity.name}"
      end

      @legal_entity
    end

  end
end
