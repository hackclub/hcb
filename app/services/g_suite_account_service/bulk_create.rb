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
    # Google Workspace's limit
    MAX_NAME_LENGTH = 60

    Result = Struct.new(:success?, :queued_count, :skipped_addresses, :errors, keyword_init: true)

    def initialize(g_suite:, csv_file:, current_user:)
      @g_suite = g_suite
      @csv_file = csv_file
      @current_user = current_user
    end

    def run
      rows, header_mapping = parse_csv
      to_create, skipped_addresses = validate_rows!(rows, header_mapping)
      enqueue(to_create, skipped_addresses)
    rescue ValidationError => e
      failure(e.errors)
    rescue CSV::MalformedCSVError => e
      failure(["Invalid CSV format: #{e.message}"])
    rescue Encoding::UndefinedConversionError, Encoding::InvalidByteSequenceError
      failure(["Invalid file: please upload a valid UTF-8 encoded CSV file"])
    rescue ArgumentError => e
      if e.message.include?("invalid byte sequence")
        failure(["Invalid file: please upload a valid UTF-8 encoded CSV file"])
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

        # So that headers like "First Name" or "backup-email" match too
        normalized = original.to_s.strip.downcase.gsub(/[\s-]+/, "_")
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

      existing_addresses = GSuiteAccount.where(g_suite_id: @g_suite.id).pluck(:address).map(&:downcase).to_set
      existing_aliases = GSuiteAlias.joins(:g_suite_account).where(g_suite_account: { g_suite_id: @g_suite.id }).pluck(:address).map(&:downcase).to_set
      seen_addresses = {}
      to_create = []
      skipped_addresses = []

      rows.each do |row, line_number|
        attrs = extract_attributes(row, header_mapping)
        address_problem = address_error(attrs, line_number)
        full_address = "#{attrs[:address]}@#{@g_suite.domain}".downcase if address_problem.nil?

        if full_address && existing_addresses.include?(full_address) && !seen_addresses.key?(full_address)
          # Already created, most likely by an earlier upload of this CSV.
          seen_addresses[full_address] = line_number
          skipped_addresses << full_address
          next
        end

        row_errors = [*address_problem, *validate_row(attrs, line_number)]

        if full_address
          if existing_aliases.include?(full_address)
            row_errors << "Row #{line_number}: an alias already exists for #{full_address}"
          elsif seen_addresses.key?(full_address)
            row_errors << "Row #{line_number}: #{full_address} is a duplicate of row #{seen_addresses[full_address]}"
          else
            seen_addresses[full_address] = line_number
          end
        end

        errors.concat(row_errors)
        to_create << attrs.merge(line_number:)
      end

      remaining = @g_suite.max_accounts - @g_suite.accounts.count
      if to_create.size > remaining
        errors.unshift("This upload would create #{to_create.size} accounts, but #{@g_suite.domain} only has room for #{[remaining, 0].max} more (quota of #{@g_suite.max_accounts})")
      end

      if errors.any?
        total_errors = errors.count
        if total_errors > MAX_ERRORS_TO_DISPLAY
          errors = errors.first(MAX_ERRORS_TO_DISPLAY)
          errors << "...and #{total_errors - MAX_ERRORS_TO_DISPLAY} more errors"
        end
        raise ValidationError.new(errors)
      end

      [to_create, skipped_addresses]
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
      elsif !attrs[:address].match?(GSuiteAddressValidator::USERNAME_FORMAT)
        "Row #{line_number}: '#{attrs[:address]}' is not a valid address (use only letters, numbers, dashes, underscores, apostrophes, and periods, with no period at the start or end or two in a row)"
      elsif attrs[:address].length > GSuiteAccount::MAX_USERNAME_LENGTH
        "Row #{line_number}: address can't be longer than #{GSuiteAccount::MAX_USERNAME_LENGTH} characters before the @"
      end
    end

    def validate_row(attrs, line_number)
      errors = []

      %i[first_name last_name].each do |field|
        if attrs[field].blank?
          errors << "Row #{line_number}: #{field} is required"
        elsif attrs[field].length > MAX_NAME_LENGTH
          errors << "Row #{line_number}: #{field} can't be longer than #{MAX_NAME_LENGTH} characters"
        end
      end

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

      # address_error already covers the address
      account.errors.reject { |e| e.attribute.in?([:base, :address]) || e.type.in?([:taken, :blank]) }.map(&:full_message)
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

    def enqueue(to_create, skipped_addresses)
      if to_create.any?
        GSuite::BulkCreateAccountsJob.perform_later(g_suite: @g_suite, current_user: @current_user, rows: to_create, skipped_addresses:)
      end

      Result.new(success?: true, queued_count: to_create.size, skipped_addresses:, errors: [])
    end

    def failure(errors)
      Result.new(success?: false, queued_count: 0, skipped_addresses: [], errors:)
    end

  end
end
