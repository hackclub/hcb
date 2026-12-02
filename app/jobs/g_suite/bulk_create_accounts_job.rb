# frozen_string_literal: true

class GSuite
  # Creates the accounts from a validated bulk upload CSV (see
  # GSuiteAccountService::BulkCreate), then emails the uploader a report of
  # what happened to each row.
  #
  # A failed row doesn't stop the rest. Rows whose address already has an
  # account are skipped, so the job is safe to re-run and the CSV is safe to
  # re-upload after fixing the rows that failed.
  class BulkCreateAccountsJob < ApplicationJob
    queue_as :default

    # Every row is accounted for in the report email; retrying would only
    # re-send it.
    sidekiq_options retry: false

    def perform(g_suite:, current_user:, rows:)
      results = create_accounts(g_suite, current_user, rows)

      GSuiteAccountMailer.with(g_suite:, recipient: current_user, results:).notify_creator_of_bulk_upload.deliver_later
    end

    private

    def create_accounts(g_suite, current_user, rows)
      remote_org_unit = begin
        GSuiteService::FindOrCreateRemoteOrgUnit.new(g_suite:).run
      rescue => e
        Rails.error.report(e)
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
      rescue => e
        Rails.error.report(e)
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
