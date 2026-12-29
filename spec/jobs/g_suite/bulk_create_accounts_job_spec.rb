# frozen_string_literal: true

require "rails_helper"

RSpec.describe GSuite::BulkCreateAccountsJob do
  let_it_be(:g_suite) { create(:g_suite, domain: "event.example.com", aasm_state: "verified") }
  let_it_be(:current_user) { create(:user, :make_admin) }
  let(:remote_org_unit) { double("remoteOrgUnit", org_unit_id: "id:1234", org_unit_path: "/Events/E1 G1") }

  before do
    allow_any_instance_of(GSuiteService::FindOrCreateRemoteOrgUnit).to receive(:run).and_return(remote_org_unit)
    allow_any_instance_of(Partners::Google::GSuite::CreateUser).to receive(:run)
  end

  def row(address, line_number)
    { first_name: "First", last_name: "Last", address:, backup_email: "#{address}@example.org", line_number: }
  end

  def perform(rows, skipped_addresses: [])
    described_class.perform_now(g_suite:, current_user:, rows:, skipped_addresses:)
  end

  def report
    perform_enqueued_jobs
    ActionMailer::Base.deliveries.find { |mail| mail.to == [current_user.email] }
  end

  def text(mail)
    mail.text_part.decoded.squish
  end

  it "creates an account for each row" do
    expect { perform([row("jane", 2), row("john", 3)]) }.to change(g_suite.accounts, :count).by(2)

    expect(g_suite.accounts.pluck(:address)).to contain_exactly("jane@event.example.com", "john@event.example.com")
  end

  it "keeps going past a row that fails" do
    allow_any_instance_of(Partners::Google::GSuite::CreateUser).to receive(:run).and_wrap_original do |original, *args|
      raise Google::Apis::ClientError.new("Entity already exists.") if original.receiver.instance_variable_get(:@primary_email) == "jane@event.example.com"

      original.call(*args)
    end
    expect(Rails.error).not_to receive(:report)

    perform([row("jane", 2), row("john", 3)])

    expect(g_suite.accounts.pluck(:address)).to eq(["john@event.example.com"])
  end

  it "reports unexpected errors with the row" do
    allow_any_instance_of(Partners::Google::GSuite::CreateUser).to receive(:run).and_raise(RuntimeError, "boom")
    expect(Rails.error).to receive(:report).with(an_instance_of(RuntimeError), context: hash_including(line_number: 2, address: "jane@event.example.com"))

    perform([row("jane", 2)])
  end

  it "skips an address that got an account after the upload" do
    create(:g_suite_account, g_suite:, address: "jane@event.example.com")

    expect { perform([row("jane", 2), row("john", 3)]) }.to change(g_suite.accounts, :count).by(1)
  end

  it "emails the uploader a report of created, skipped and failed rows" do
    create(:g_suite_account, g_suite:, address: "jo@event.example.com")
    allow_any_instance_of(Partners::Google::GSuite::CreateUser).to receive(:run).and_wrap_original do |original, *args|
      raise Google::Apis::ClientError.new("Entity already exists.") if original.receiver.instance_variable_get(:@primary_email) == "john@event.example.com"

      original.call(*args)
    end

    perform([row("jane", 2), row("john", 3), row("jo", 4)], skipped_addresses: ["sam@event.example.com"])

    mail = report
    body = text(mail)
    expect(mail.subject).to eq("Bulk Google Workspace upload for #{g_suite.event.name}: 1 created, 1 failed")
    expect(body).to include("Row 3 (john@event.example.com): Entity already exists.")
    expect(body).to include("jane@event.example.com")
    expect(body).to include("2 already existed and were skipped")
    expect(body).to include("jo@event.example.com", "sam@event.example.com")
  end

  it "fails every row when the organizational unit can't be set up" do
    allow_any_instance_of(GSuiteService::FindOrCreateRemoteOrgUnit).to receive(:run).and_raise(Google::Apis::ServerError.new("Backend Error"))

    expect { perform([row("jane", 2)]) }.not_to change(GSuiteAccount, :count)

    expect(text(report)).to include("Row 2 (jane@event.example.com): couldn't set up the Google Workspace organizational unit")
  end

  it "can be retried after a crash, since it skips the accounts it already created" do
    perform([row("jane", 2)])

    expect { perform([row("jane", 2), row("john", 3)]) }.to change(g_suite.accounts, :count).by(1)
  end

  it "logs each created account in the activity feed, owned by the uploader" do
    PublicActivity.with_tracking { perform([row("jane", 2), row("john", 3)], skipped_addresses: ["jim@event.example.com"]) }

    activities = PublicActivity::Activity.where(trackable: g_suite, key: "g_suite.account_created")
    expect(activities.map(&:owner).uniq).to eq([current_user])
    expect(activities.map { |a| a.parameters[:address] }).to contain_exactly("jane@event.example.com", "john@event.example.com")
  end
end
