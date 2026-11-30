# frozen_string_literal: true

require "csv"

module GSuiteAccountService
  class BulkCreate
    class ValidationError < StandardError
      attr_reader :errors

      def initialize(errors)
        @errors = errors
        super("CSV validation failed")
      end

    end

    REQUIRED_HEADERS = %w[first_name last_name address backup_email].freeze
    MAX_ERRORS_TO_DISPLAY = 10
    MAX_FILE_SIZE_BYTES = 1.megabyte
    USERNAME_FORMAT = /\A[a-z0-9_'-](?:[a-z0-9._'-]*[a-z0-9_'-])?\z/

    Result = Struct.new(:success?, :g_suite_accounts, :errors, keyword_init: true)

    def initialize(g_suite:, csv_file:, current_user:)
      @g_suite = g_suite
      @csv_file = csv_file
      @current_user = current_user
    end

    def run
      rows, header_mapping = parse_csv
      attributes = validate_rows!(rows, header_mapping)
      create_accounts(attributes)
    rescue ValidationError => e
      Result.new(success?: false, g_suite_accounts: [], errors: e.errors)
    rescue CSV::MalformedCSVError => e
      Result.new(success?: false, g_suite_accounts: [], errors: ["Invalid CSV format: #{e.message}"])
    rescue Encoding::UndefinedConversionError, Encoding::InvalidByteSequenceError
      Result.new(success?: false, g_suite_accounts: [], errors: ["Invalid file: please upload a valid UTF-8 encoded CSV file"])
    rescue ArgumentError => e
      if e.message.include?("invalid byte sequence")
        Result.new(success?: false, g_suite_accounts: [], errors: ["Invalid file: please upload a valid UTF-8 encoded CSV file"])
      else
        raise
      end
    end

    private

    def parse_csv
      validate_file_size!

      content = @csv_file.read.force_encoding("UTF-8")
      content = content.delete_prefix("\uFEFF")

      table = CSV.parse(content, headers: true)

      if table.headers.empty? || table.headers.all?(&:nil?)
        raise ValidationError.new(["CSV file is empty or has no headers"])
      end

      header_mapping = {}
      table.headers.each do |original|
        next if original.nil?

        normalized = original.to_s.strip.downcase
        header_mapping[normalized] = original
      end

      rows = table.each.with_index(2).reject { |row, _line_number| row.fields.all?(&:blank?) }

      [rows, header_mapping]
    end

    def validate_file_size!
      return unless @csv_file.respond_to?(:size)

      if @csv_file.size > MAX_FILE_SIZE_BYTES
        raise ValidationError.new(["File is too large. Maximum size is 1 MB."])
      end
    end

    def validate_rows!(rows, header_mapping)
      errors = []

      missing_headers = REQUIRED_HEADERS - header_mapping.keys
      if missing_headers.any?
        raise ValidationError.new(["Missing required headers: #{missing_headers.join(", ")}"])
      end

      if rows.empty?
        raise ValidationError.new(["CSV file has no data rows"])
      end

      remaining = @g_suite.max_accounts - @g_suite.accounts.count
      if rows.size > remaining
        errors << "This upload would create #{rows.size} accounts, but #{@g_suite.domain} only has room for #{[remaining, 0].max} more (quota of #{@g_suite.max_accounts})"
      end

      existing_addresses = @g_suite.accounts.pluck(:address).map(&:downcase).to_set
      existing_aliases = GSuiteAlias.joins(:g_suite_account).where(g_suite_account: { g_suite_id: @g_suite.id }).pluck(:address).map(&:downcase).to_set
      seen_addresses = {}

      attributes = rows.map do |row, line_number|
        attrs = extract_attributes(row, header_mapping)
        address_problem = address_error(attrs, line_number)
        row_errors = [*address_problem, *validate_row(attrs, line_number)]

        if address_problem.nil?
          full_address = "#{attrs[:address]}@#{@g_suite.domain}".downcase

          if existing_addresses.include?(full_address)
            row_errors << "Row #{line_number}: an account already exists for #{full_address}"
          elsif existing_aliases.include?(full_address)
            row_errors << "Row #{line_number}: an alias already exists for #{full_address}"
          elsif seen_addresses.key?(full_address)
            row_errors << "Row #{line_number}: #{full_address} is a duplicate of row #{seen_addresses[full_address]}"
          else
            seen_addresses[full_address] = line_number
          end
        end

        errors.concat(row_errors)
        [attrs, line_number]
      end

      if errors.any?
        total_errors = errors.count
        if total_errors > MAX_ERRORS_TO_DISPLAY
          errors = errors.first(MAX_ERRORS_TO_DISPLAY)
          errors << "...and #{total_errors - MAX_ERRORS_TO_DISPLAY} more errors"
        end
        raise ValidationError.new(errors)
      end

      attributes
    end

    def extract_attributes(row, header_mapping)
      {
        first_name: get_field(row, header_mapping, "first_name")&.strip,
        last_name: get_field(row, header_mapping, "last_name")&.strip,
        address: normalize_address(get_field(row, header_mapping, "address")),
        backup_email: get_field(row, header_mapping, "backup_email")&.strip&.downcase,
      }
    end

    def address_error(attrs, line_number)
      if attrs[:address].blank?
        "Row #{line_number}: address is required"
      elsif attrs[:address] == :wrong_domain
        "Row #{line_number}: address must be on the #{@g_suite.domain} domain"
      elsif !attrs[:address].match?(USERNAME_FORMAT)
        "Row #{line_number}: '#{attrs[:address]}' is not a valid address (use only letters, numbers, dashes, underscores, apostrophes, and periods)"
      end
    end

    def validate_row(attrs, line_number)
      errors = []

      errors << "Row #{line_number}: first_name is required" if attrs[:first_name].blank?
      errors << "Row #{line_number}: last_name is required" if attrs[:last_name].blank?

      if attrs[:backup_email].blank?
        errors << "Row #{line_number}: backup_email is required"
      elsif ValidatesEmailFormatOf.validate_email_format(attrs[:backup_email]).present?
        errors << "Row #{line_number}: '#{attrs[:backup_email]}' is not a valid backup email"
      elsif attrs[:backup_email].end_with?("@#{@g_suite.domain}")
        errors << "Row #{line_number}: backup_email can't be on the #{@g_suite.domain} domain"
      elsif (model_errors = model_errors_for(attrs)).any?
        errors.concat(model_errors.map { |message| "Row #{line_number}: #{message}" })
      end

      errors
    end

    def model_errors_for(attrs)
      account = GSuiteAccount.new(
        g_suite_id: @g_suite.id,
        creator: @current_user,
        first_name: attrs[:first_name],
        last_name: attrs[:last_name],
        address: "#{attrs[:address]}@#{@g_suite.domain}",
        backup_email: attrs[:backup_email],
      )
      account.valid?(:create)

      account.errors.reject { |e| e.attribute == :base || e.type.in?([:taken, :blank]) }.map(&:full_message)
    end

    def normalize_address(value)
      address = value.to_s.strip.downcase
      return nil if address.blank?
      return address unless address.include?("@")

      username, domain = address.split("@", 2)
      return :wrong_domain unless domain == @g_suite.domain.downcase

      username
    end

    def get_field(row, header_mapping, field_name)
      original_header = header_mapping[field_name]
      return nil unless original_header

      row[original_header]
    end

    def create_accounts(attributes)
      created = []

      attributes.each_with_index do |(attrs, line_number), index|
        created << GSuiteAccountService::Create.new(
          g_suite: @g_suite,
          current_user: @current_user,
          **attrs
        ).run
      rescue => e
        Rails.error.report(e)

        message = "Row #{line_number} (#{attrs[:address]}@#{@g_suite.domain}) failed: #{e.message}."
        message += if created.empty?
                     " No accounts were created"
                   elsif created.one?
                     " The 1 account before it was created"
                   else
                     " The #{created.size} accounts before it were created"
                   end
        message += "; the remaining rows were not processed" if index < attributes.size - 1

        return Result.new(success?: false, g_suite_accounts: created, errors: [message])
      end

      Result.new(success?: true, g_suite_accounts: created, errors: [])
    end

  end
end
