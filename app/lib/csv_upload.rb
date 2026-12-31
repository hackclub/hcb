# frozen_string_literal: true

require "csv"

# Reads a CSV that someone uploaded to create records in bulk. Anything wrong
# with the file raises InvalidError, whose `errors` can be shown to the uploader.
class CsvUpload
  class InvalidError < StandardError
    attr_reader :errors

    def initialize(errors)
      @errors = errors
      super("CSV validation failed")
    end

  end

  MAX_ERRORS_TO_DISPLAY = 10
  MAX_FILE_SIZE_BYTES = 1.megabyte

  # Raises InvalidError if there are any errors, keeping only the first few.
  def self.validate!(errors)
    return if errors.empty?

    if errors.size > MAX_ERRORS_TO_DISPLAY
      errors = [*errors.first(MAX_ERRORS_TO_DISPLAY), "...and #{errors.size - MAX_ERRORS_TO_DISPLAY} more errors"]
    end

    raise InvalidError.new(errors)
  end

  def initialize(file, required_headers:)
    @file = file
    @required_headers = required_headers
  end

  # Returns a [row, line_number] pair for each row that isn't blank. A row is a
  # hash of stripped values, keyed by header.
  def rows
    (header_fields, _line_number), *data = parse.each.with_index(1).reject { |fields, _line_number| fields.all?(&:blank?) }
    raise InvalidError.new(["CSV file is empty or has no headers"]) if header_fields.nil?

    headers = header_fields.map { |header| normalize_header(header) }

    missing_headers = @required_headers - headers
    raise InvalidError.new(["Missing required headers: #{missing_headers.join(", ")}"]) if missing_headers.any?
    raise InvalidError.new(["CSV file has no data rows"]) if data.empty?

    data.map { |fields, line_number| [headers.zip(fields.map { |field| field&.strip }).to_h, line_number] }
  end

  private

  def parse
    if @file.respond_to?(:size) && @file.size > MAX_FILE_SIZE_BYTES
      raise InvalidError.new(["File is too large. Maximum size is 1 MB."])
    end

    content = @file.read.force_encoding("UTF-8")
    raise InvalidError.new(["Invalid file: please upload a valid UTF-8 encoded CSV file"]) unless content.valid_encoding?

    # Excel may add a BOM (Byte Order Mark)
    CSV.parse(content.delete_prefix("\uFEFF"))
  rescue CSV::MalformedCSVError => e
    raise InvalidError.new(["Invalid CSV format: #{e.message}"])
  end

  # So that headers like "First Name" or "backup-email" match too
  def normalize_header(header)
    header.to_s.strip.downcase.gsub(/[\s-]+/, "_")
  end

end
