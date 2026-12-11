# frozen_string_literal: true

class GSuite
  # Creates the accounts from a validated bulk upload CSV (see
  # GSuiteAccountService::BulkCreate), then emails the uploader a report of
  # what happened to each row.
  #
  # A failed row doesn't stop the rest. Rows whose address already has an
  # account are skipped, so the job is safe to retry and the CSV is safe to
  # re-upload after fixing the rows that failed.
  class BulkCreateAccountsJob < ApplicationJob
    queue_as :default

    discard_on ActiveJob::DeserializationError

    # Expected outcomes for a row, like Google refusing an address that's taken
    # or the quota filling up. The report email tells the uploader about them.
    ROW_ERRORS = [Google::Apis::ClientError, ActiveRecord::RecordInvalid].freeze

    # skipped_addresses: addresses that already had an account when the CSV was
    # uploaded, so that the report covers every row of the CSV
    def perform(g_suite:, current_user:, rows:, skipped_addresses: [])
      results = skipped_addresses.map { |address| { line_number: nil, address:, status: "skipped", message: "an account already exists" } }
      results += create_accounts(g_suite, current_user, rows)

      GSuiteAccountMailer.with(g_suite:, recipient: current_user, results:).notify_creator_of_bulk_upload.deliver_later
    end

    private

    def create_accounts(g_suite, current_user, rows)
      remote_org_unit = begin
        GSuiteService::FindOrCreateRemoteOrgUnit.new(g_suite:).run
      rescue => e
        Rails.error.report(e, context: { g_suite_id: g_suite.id })
        return rows.map { |row| result(row, g_suite, "failed", "couldn't set up the Google Workspace organizational unit: #{e.message}") }
      end

      rows.map do |row|
        address = full_address(row, g_suite)

        if g_suite.accounts.where("LOWER(address) = ?", address).exists?
          next result(row, g_suite, "skipped", "an account already exists")
        end

        GSuiteAccountService::Create.new(
          g_suite:,
          current_user:,
          remote_org_unit:,
          **row.slice(:first_name, :last_name, :address, :backup_email)
        ).run

        result(row, g_suite, "created")
      rescue *ROW_ERRORS => e
        result(row, g_suite, "failed", e.message)
      rescue => e
        Rails.error.report(e, context: { g_suite_id: g_suite.id, line_number: row[:line_number], address: })
        result(row, g_suite, "failed", e.message)
      end
    end

    def full_address(row, g_suite)
      "#{row[:address]}@#{g_suite.domain}".downcase
    end

    def result(row, g_suite, status, message = nil)
      { line_number: row[:line_number], address: full_address(row, g_suite), status:, message: }
    end

  end

end
