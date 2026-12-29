# frozen_string_literal: true

require "rails_helper"

RSpec.describe GSuiteAccountService::Create, type: :model do
  let_it_be(:g_suite) { create(:g_suite, domain: "event.example.com") }
  let_it_be(:current_user) { create(:user) }
  let_it_be(:event) { create(:event) }

  let(:backup_email) { "backup@mailinator.com" }
  let(:address) { "address" }
  let(:first_name) { "First" }
  let(:last_name) { "Last" }

  let(:remote_org_unit) do
    ou_name = "##{event.id} G##{g_suite.id}"
    double("remoteOrgUnit", name: ou_name, org_unit_id: "id:1234", org_unit_path: "/Events/#{ou_name}")
  end

  let(:service) do
    GSuiteAccountService::Create.new(
      g_suite:,
      current_user:,

      backup_email:,
      address:,
      first_name:,
      last_name:
    )
  end

  before do
    allow_any_instance_of(::Partners::Google::GSuite::OrgUnit).to receive(:run).and_return(remote_org_unit)
    allow_any_instance_of(::Partners::Google::GSuite::CreateUser).to receive(:run).and_return(remote_org_unit)
  end

  it "creates g suite account" do
    expect do
      service.run
    end.to change(GSuiteAccount, :count).by(1)
  end

  it "sends 1 mailer" do
    g_suite_account = nil

    perform_enqueued_jobs do
      g_suite_account = service.run
    end

    mail = ActionMailer::Base.deliveries.last

    expect(mail.to).to eql(["backup@mailinator.com"])
    expect(mail.subject).to include("Your Google Workspace account via HCB is ready")
    expect(mail.body.encoded).to include("address@event.example.com")
    expect(mail.body.encoded).to include(g_suite_account.initial_password)
  end

  it "doesn't put the password in the enqueued job's arguments" do
    g_suite_account = service.run

    arguments = enqueued_jobs.last["arguments"].to_s
    expect(arguments).to include("notify_user_of_activation")
    expect(arguments).not_to include(g_suite_account.initial_password)
  end

  it "enqueues the email once the account is committed" do
    open_transactions = ActiveRecord::Base.connection.open_transactions
    allow(GSuiteAccountMailer).to receive(:with).and_wrap_original do |original, *args, **kwargs|
      expect(ActiveRecord::Base.connection.open_transactions).to eq(open_transactions)
      original.call(*args, **kwargs)
    end

    service.run

    expect(GSuiteAccountMailer).to have_received(:with).once
  end

  context "when remote org unit does not exist" do
    before do
      allow_any_instance_of(::Partners::Google::GSuite::OrgUnit).to receive(:run).and_return(nil)
      allow_any_instance_of(::Partners::Google::GSuite::CreateOrgUnit).to receive(:run).and_return(remote_org_unit)
    end

    it "creates the remote org unit and creates the g suite account" do
      expect do
        service.run
      end.to change(GSuiteAccount, :count).by(1)
    end

    it "assigns remote_org_unit_id" do
      expect do
        service.run
      end.to change(g_suite.reload, :remote_org_unit_id).to("id:1234")
    end

    it "assigns remote_org_unit_path" do
      expect do
        service.run
      end.to change(g_suite.reload, :remote_org_unit_path).to("/Events/##{event.id} G##{g_suite.id}")
    end
  end

  context "when remote create user fails" do
    before do
      allow_any_instance_of(::Partners::Google::GSuite::CreateUser).to receive(:run).and_raise(ArgumentError)
    end

    it "does not create g suite account" do
      expect do
        service.run rescue nil
      end.not_to change(GSuiteAccount, :count)
    end

    it "raises an error" do
      expect do
        service.run
      end.to raise_error(ArgumentError)
    end
  end

  context "when the address has whitespace around it" do
    let(:address) { " address " }

    it "ignores it" do
      expect(service.run.address).to eq("address@event.example.com")
    end
  end

  context "when the address has another domain in it" do
    let(:address) { "ceo@other.example.com" }

    it "raises a readable error without calling Google" do
      expect_any_instance_of(::Partners::Google::GSuite::CreateUser).not_to receive(:run)

      expect { service.run }.to raise_error(ActiveRecord::RecordInvalid, /Address can only have letters, numbers,/)
      expect(GSuiteAccount.count).to eq(0)
    end
  end

  context "when g suite account quota is reached" do
    before do
      g_suite.update!(max_accounts: 1)
      GSuiteAccount.create!(
        g_suite:,
        creator: current_user,
        backup_email: "a@example.com",
        address: "asl@event.example.com",
        first_name: "Test",
        last_name: "User",
        accepted_at: DateTime.now
      )
    end

    it "does not create an account" do
      expect do
        service.run rescue nil
      end.not_to change(GSuiteAccount, :count)
    end

    it "raises an error" do
      expect do
        service.run
      end.to raise_error(ActiveRecord::RecordInvalid)
    end
  end

  describe "private" do
    describe "#full_email_address" do
      it "builds" do
        result = service.send(:full_email_address)

        expect(result).to eql("address@event.example.com")
      end
    end
  end

  describe "activity feed" do
    around { |example| PublicActivity.with_tracking { example.run } }

    it "logs the new address on the domain, owned by the creator" do
      service.run

      expect(PublicActivity::Activity.where(key: "g_suite.account_created").sole).to have_attributes(
        trackable: g_suite, owner: current_user, event_id: g_suite.event_id,
        parameters: { domain: "event.example.com", address: "address@event.example.com" }
      )
    end

    it "logs nothing when Google refuses the account" do
      allow_any_instance_of(::Partners::Google::GSuite::CreateUser).to receive(:run).and_raise(Google::Apis::ClientError.new("Entity already exists."))

      expect { service.run }.to raise_error(Google::Apis::ClientError)
      expect(PublicActivity::Activity.where(trackable: g_suite)).to be_empty
    end
  end
end
