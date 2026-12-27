# frozen_string_literal: true

require "rails_helper"

RSpec.describe GSuiteAccountService::BulkCreate do
  let_it_be(:g_suite) { create(:g_suite, domain: "event.example.com", aasm_state: "verified") }
  let_it_be(:current_user) { create(:user, :make_admin) }

  def run(content)
    described_class.new(g_suite:, csv_file: StringIO.new(content), current_user:).run
  end

  def csv(*rows)
    (["first_name,last_name,address,backup_email"] + rows).join("\n")
  end

  it "enqueues the job with each row" do
    result = nil

    expect do
      result = run(csv("Jane,Doe,jane,jane@example.org", "John,Smith,john@event.example.com,john@example.org"))
    end.to have_enqueued_job(GSuite::BulkCreateAccountsJob).with(
      g_suite:,
      current_user:,
      rows: [
        { first_name: "Jane", last_name: "Doe", address: "jane", backup_email: "jane@example.org", line_number: 2 },
        { first_name: "John", last_name: "Smith", address: "john", backup_email: "john@example.org", line_number: 3 },
      ],
      skipped_addresses: []
    )

    expect(result.success?).to be(true)
    expect(result.queued_count).to eq(2)
  end

  it "accepts headers with spaces, dashes and capitals" do
    result = run("First Name,Last-Name,Address,Backup Email\nJane,Doe,jane,jane@example.org")

    expect(result.success?).to be(true)
    expect(result.queued_count).to eq(1)
  end

  it "skips rows whose address already has an account, and passes them to the job for its report" do
    create(:g_suite_account, g_suite:, address: "jane@event.example.com")
    result = nil

    expect do
      result = run(csv("Jane,Doe,Jane,jane@example.org", "John,Smith,john,john@example.org"))
    end.to have_enqueued_job(GSuite::BulkCreateAccountsJob).with(hash_including(skipped_addresses: ["jane@event.example.com"]))

    expect(result.success?).to be(true)
    expect(result.queued_count).to eq(1)
    expect(result.skipped_addresses).to eq(["jane@event.example.com"])
  end

  it "doesn't enqueue the job when every row already has an account" do
    create(:g_suite_account, g_suite:, address: "jane@event.example.com")
    result = nil

    expect { result = run(csv("Jane,Doe,jane,jane@example.org")) }.not_to have_enqueued_job(GSuite::BulkCreateAccountsJob)

    expect(result.success?).to be(true)
    expect(result.queued_count).to eq(0)
  end

  describe "rejecting the upload" do
    def expect_errors(content, *errors)
      result = nil

      expect { result = run(content) }.not_to have_enqueued_job(GSuite::BulkCreateAccountsJob)

      expect(result.success?).to be(false)
      expect(result.errors).to include(*errors)
    end

    it "when headers are missing" do
      expect_errors("first_name,last_name\nJane,Doe", "Missing required headers: address, backup_email")
    end

    it "when the file is empty" do
      expect_errors("", "CSV file is empty or has no headers")
    end

    it "when there are no data rows" do
      expect_errors(csv, "CSV file has no data rows")
    end

    it "when the file is too large" do
      expect_errors(csv("Jane,Doe,jane,jane@example.org") + ("\n" * 1.megabyte), "File is too large. Maximum size is 1 MB.")
    end

    it "when an address is on another domain" do
      expect_errors(csv("Jane,Doe,jane@other.example.com,jane@example.org"), "Row 2: address must be on the event.example.com domain")
    end

    it "when an address appears twice" do
      expect_errors(csv("Jane,Doe,jane,jane@example.org", "Janet,Doe,JANE,janet@example.org"), "Row 3: jane@event.example.com is a duplicate of row 2")
    end

    it "when an address is taken by an alias" do
      create(:g_suite_alias, g_suite_account: create(:g_suite_account, g_suite:), address: "jane@event.example.com")

      expect_errors(csv("Jane,Doe,jane,jane@example.org"), "Row 2: an alias already exists for jane@event.example.com")
    end

    it "when it would go over the quota" do
      g_suite.update!(max_accounts: 2)
      create(:g_suite_account, g_suite:)

      expect_errors(csv("Jane,Doe,jane,jane@example.org", "John,Smith,john,john@example.org"),
                    "This upload would create 2 accounts, but event.example.com only has room for 1 more (quota of 2)")
    end

    it "when a field is missing" do
      expect_errors(csv("Jane,,jane,jane@example.org"), "Row 2: last_name is required")
    end

    it "when a name or username is longer than Google allows" do
      expect_errors(csv("#{"a" * 61},Doe,#{"j" * 65},jane@example.org"),
                    "Row 2: first_name can't be longer than 60 characters",
                    "Row 2: address can't be longer than 64 characters before the @")
    end

    it "when a username isn't one Google allows, with one error for the row" do
      ["jane..doe", ".jane", "jane+doe"].each do |username|
        result = run(csv("Jane,Doe,#{username},jane@example.org"))

        expect(result.errors).to contain_exactly(start_with("Row 2: '#{username}' is not a valid address"))
      end
    end

    it "when the backup email is on the same domain" do
      expect_errors(csv("Jane,Doe,jane,jane2@event.example.com"), "Row 2: backup_email can't be on the event.example.com domain")
    end
  end
end
