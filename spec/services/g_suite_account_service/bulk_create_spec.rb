# frozen_string_literal: true

require "rails_helper"

RSpec.describe GSuiteAccountService::BulkCreate do
  let(:g_suite) { create(:g_suite, domain: "event.example.com") }
  let(:current_user) { create(:user, :make_admin) }

  let(:remote_org_unit) do
    double("remoteOrgUnit", org_unit_id: "id:1234", org_unit_path: "/Events/test")
  end

  before do
    allow_any_instance_of(::Partners::Google::GSuite::OrgUnit).to receive(:run).and_return(remote_org_unit)
    allow_any_instance_of(::Partners::Google::GSuite::CreateUser).to receive(:run).and_return(true)
  end

  def run(csv_content)
    described_class.new(g_suite:, csv_file: StringIO.new(csv_content), current_user:).run
  end

  context "with a valid CSV" do
    it "creates an account for each row" do
      result = nil

      expect do
        result = run(<<~CSV)
          first_name,last_name,address,backup_email
          Jane,Doe,jane,jane@example.com
          John,Smith,John.Smith@Event.Example.com,JOHN@example.com
        CSV
      end.to change(GSuiteAccount, :count).by(2)

      expect(result.success?).to be true
      expect(result.errors).to be_empty
      expect(result.g_suite_accounts.map(&:address)).to contain_exactly("jane@event.example.com", "john.smith@event.example.com")

      john = result.g_suite_accounts.find { |a| a.first_name == "John" }
      expect(john.last_name).to eq("Smith")
      expect(john.backup_email).to eq("john@example.com")
      expect(john.creator).to eq(current_user)
    end

    it "accepts headers in any case and order, with a BOM" do
      result = run("\xEF\xBB\xBFBackup_Email,Address,Last_Name,First_Name\njane@example.com,jane,Doe,Jane\n")

      expect(result.success?).to be true
      expect(result.g_suite_accounts.first.address).to eq("jane@event.example.com")
    end
  end

  context "with an invalid CSV" do
    it "reports missing headers" do
      result = run("first_name,last_name\nJane,Doe\n")

      expect(result.success?).to be false
      expect(result.errors).to eq(["Missing required headers: address, backup_email"])
    end

    it "reports a CSV with no rows" do
      result = run("first_name,last_name,address,backup_email\n")

      expect(result.success?).to be false
      expect(result.errors).to eq(["CSV file has no data rows"])
    end

    it "reports every invalid row and creates nothing" do
      result = nil

      expect do
        result = run(<<~CSV)
          first_name,last_name,address,backup_email
          Jane,Doe,jane,jane@example.com
          ,Doe,bad address!,not-an-email
          John,Smith,john@other.com,john@event.example.com
        CSV
      end.not_to change(GSuiteAccount, :count)

      expect(result.success?).to be false
      expect(result.errors).to include(
        "Row 3: first_name is required",
        "Row 3: 'bad address!' is not a valid address (use only letters, numbers, dashes, underscores, apostrophes, and periods)",
        "Row 3: 'not-an-email' is not a valid backup email",
        "Row 4: address must be on the event.example.com domain",
        "Row 4: backup_email can't be on the event.example.com domain",
      )
      expect(result.errors.none? { |e| e.start_with?("Row 2") }).to be true
    end

    it "numbers rows by their line in the file, skipping blank lines" do
      result = run("first_name,last_name,address,backup_email\n\nJane,Doe,jane,jane@example.com\n,,,\n,Smith,john,john@example.com\n")

      expect(result.success?).to be false
      expect(result.errors).to eq(["Row 5: first_name is required"])
    end

    it "reports addresses that are already taken" do
      create(:g_suite_account, g_suite:, address: "jane@event.example.com")
      account = create(:g_suite_account, g_suite:, address: "someone@event.example.com")
      allow_any_instance_of(GSuiteAlias).to receive(:create_alias_with_google)
      create(:g_suite_alias, g_suite_account: account, address: "team@event.example.com")

      result = run(<<~CSV)
        first_name,last_name,address,backup_email
        Jane,Doe,Jane,jane@example.com
        Team,Inbox,team,team@example.com
        John,Smith,john,john@example.com
        Johnny,Smith,JOHN,johnny@example.com
      CSV

      expect(result.success?).to be false
      expect(result.errors).to contain_exactly(
        "Row 2: an account already exists for jane@event.example.com",
        "Row 3: an alias already exists for team@event.example.com",
        "Row 5: john@event.example.com is a duplicate of row 4",
      )
    end

    it "reports backup emails the model rejects" do
      result = run(<<~CSV)
        first_name,last_name,address,backup_email
        Jane,Doe,jane,jane@gmx.com
      CSV

      expect(result.success?).to be false
      expect(result.errors).to eq(["Row 2: Backup email provider is unsupported. Please try with another email address."])
    end

    it "reports when the upload would exceed the quota" do
      g_suite.update!(max_accounts: 2)
      create(:g_suite_account, g_suite:)

      result = run(<<~CSV)
        first_name,last_name,address,backup_email
        Jane,Doe,jane,jane@example.com
        John,Smith,john,john@example.com
      CSV

      expect(result.success?).to be false
      expect(result.errors).to eq(["This upload would create 2 accounts, but event.example.com only has room for 1 more (quota of 2)"])
    end

    it "truncates long lists of errors" do
      rows = Array.new(15) { |i| ",,user#{i},bad" }.join("\n")
      result = run("first_name,last_name,address,backup_email\n#{rows}\n")

      expect(result.errors.size).to eq(described_class::MAX_ERRORS_TO_DISPLAY + 1)
      expect(result.errors.last).to match(/\A\.\.\.and \d+ more errors\z/)
    end

    it "reports malformed CSVs" do
      result = run("first_name,last_name,address,backup_email\n\"Jane,Doe,jane,jane@example.com\n")

      expect(result.success?).to be false
      expect(result.errors.first).to start_with("Invalid CSV format")
    end
  end

  context "when Google fails partway through" do
    it "stops and reports the accounts created so far" do
      calls = 0
      allow_any_instance_of(::Partners::Google::GSuite::CreateUser).to receive(:run) do
        calls += 1
        raise "Google is down" if calls == 2

        true
      end

      result = run(<<~CSV)
        first_name,last_name,address,backup_email
        Jane,Doe,jane,jane@example.com
        John,Smith,john,john@example.com
        Jo,March,jo,jo@example.com
      CSV

      expect(result.success?).to be false
      expect(result.g_suite_accounts.map(&:address)).to eq(["jane@event.example.com"])
      expect(result.errors).to eq(["Row 3 (john@event.example.com) failed: Google is down. The 1 account before it was created; the remaining rows were not processed"])
      expect(g_suite.accounts.pluck(:address)).to eq(["jane@event.example.com"])
    end
  end
end
