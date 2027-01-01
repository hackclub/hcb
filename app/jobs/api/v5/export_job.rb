# frozen_string_literal: true

module Api
  module V5
    # Makes the file of an Export::Api. Subclasses define `content(list)`, which
    # returns the file's contents.
    #
    # `list` reads the matching list as the person who asked, with the token they
    # asked with, one page at a time. So the file holds what they could read
    # through the API when it was made, and nothing else.
    class ExportJob < ApplicationJob
      queue_as :default

      attr_reader :export

      def perform(export)
        @export = export
        return unless export.processing?
        return fail_export unless export.api_authorization.active?

        contents = content(List.new(export))
        export.transaction do
          export.file.attach(io: StringIO.new(contents), filename:, content_type: CONTENT_TYPES.fetch(export.format))
          export.update!(status: :completed, completed_at: Time.current)
        end
      rescue => e
        Rails.error.report(e)
        fail_export
      end

      CONTENT_TYPES = { "csv" => "text/csv", "json" => "application/json", "ledger" => "text/plain", "pdf" => "application/pdf" }.freeze

      private

      def content(_list) = raise(NotImplementedError)
      def filename = "#{[export.event&.slug, export.api_type, export.created_at.to_date.iso8601].compact.join("-")}.#{export.format}"
      def fail_export = export.update!(status: :failed, failed_at: Time.current)

      # The rows of the list as the API renders them.
      class List
        include Enumerable

        PAGE = 100

        def initialize(export)
          @export = export
          @operation = Exports.find(export.api_type).list
        end

        def each(&)
          after = nil
          loop do
            page = Internal.call(@operation, authorization: @export.api_authorization, query: { **@export.parameters, limit: PAGE, after: }.compact)
            page["data"].each(&)
            break unless page["has_more"]

            after = page["next_cursor"]
          end
        end

      end

    end
  end
end
