# frozen_string_literal: true

module CardGrantService
  class BulkCreate
    # Contract:
    # - Returns Result for CSV/validation errors.
    # - Raises DisbursementService::Create::UserError for disbursement failures
    #   (e.g., insufficient funds).
    # - Propagates any other unexpected errors.

    REQUIRED_HEADERS = %w[email amount_cents].freeze
    OPTIONAL_HEADERS = %w[purpose instructions one_time_use pre_authorization_required invite_message merchant_lock category_lock keyword_lock banned_merchants banned_categories].freeze

    Result = Struct.new(:success?, :card_grants, :errors, keyword_init: true)

    def initialize(event:, csv_file:, sent_by:)
      @event = event
      @csv_file = csv_file
      @sent_by = sent_by
    end

    def run
      rows = CsvUpload.new(@csv_file, required_headers: REQUIRED_HEADERS).rows
      CsvUpload.validate!(rows.flat_map { |row, line_number| validate_row(row, line_number) })
      card_grants = create_grants_atomically(rows.map(&:first))

      Result.new(success?: true, card_grants:, errors: [])
    rescue CsvUpload::InvalidError => e
      Result.new(success?: false, card_grants: [], errors: e.errors)
    end

    private

    def validate_row(row, line_number)
      errors = []

      email = row["email"]
      if email.blank?
        errors << "Row #{line_number}: email is required"
      elsif ValidatesEmailFormatOf.validate_email_format(email).present?
        errors << "Row #{line_number}: '#{email}' is not a valid email address"
      end

      amount_cents = parse_amount(row["amount_cents"])
      if amount_cents.nil?
        errors << "Row #{line_number}: amount_cents is required"
      elsif amount_cents == :negative
        errors << "Row #{line_number}: amount_cents cannot be negative"
      elsif amount_cents == :invalid
        errors << "Row #{line_number}: amount_cents must be an integer greater than 0 (in cents)"
      elsif amount_cents <= 0
        errors << "Row #{line_number}: amount_cents must be an integer greater than 0 (in cents)"
      end

      purpose = row["purpose"]
      if purpose.present? && purpose.length > CardGrant::MAXIMUM_PURPOSE_LENGTH
        errors << "Row #{line_number}: purpose exceeds maximum length of #{CardGrant::MAXIMUM_PURPOSE_LENGTH} characters"
      end

      keyword_lock_error = HasKeywordLock.error_for(row["keyword_lock"])
      if keyword_lock_error
        errors << "Row #{line_number}: keyword_lock #{keyword_lock_error}"
      end

      errors
    end

    def parse_amount(value)
      return nil if value.blank?

      cleaned = value.to_s.strip

      # Only accept positive integers (cents)
      return :negative if cleaned.start_with?("-")
      return :invalid unless cleaned.match?(/\A\d+\z/)

      cleaned.to_i
    end

    def create_grants_atomically(rows)
      card_grants = []

      ActiveRecord::Base.transaction do
        rows.each do |row|
          card_grant = build_card_grant(row)
          card_grant.save!
          card_grants << card_grant
        end
      end

      card_grants
    end

    def build_card_grant(row)
      @event.card_grants.build(
        email: row["email"],
        amount_cents: parse_amount(row["amount_cents"]),
        purpose: row["purpose"].presence,
        instructions: row["instructions"].presence,
        one_time_use: parse_boolean(row["one_time_use"]),
        pre_authorization_required: parse_boolean(row["pre_authorization_required"]),
        invite_message: row["invite_message"].presence,
        merchant_lock: parse_comma_separated(row["merchant_lock"]),
        category_lock: parse_comma_separated(row["category_lock"]),
        keyword_lock: row["keyword_lock"].presence,
        banned_merchants: parse_comma_separated(row["banned_merchants"]),
        banned_categories: parse_comma_separated(row["banned_categories"]),
        sent_by: @sent_by,
      )
    end

    def parse_boolean(value)
      return false if value.blank?

      %w[true 1 yes].include?(value.to_s.strip.downcase)
    end

    def parse_comma_separated(value)
      return nil if value.blank?

      value.to_s.split(",").map(&:strip).reject(&:blank?)
    end

  end
end
