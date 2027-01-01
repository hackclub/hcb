# frozen_string_literal: true

require "rails_helper"

RSpec.describe GSuiteService::Update, type: :model do
  let_it_be(:g_suite) { create(:g_suite, verification_key: "original_key") }

  context "when nothing changes" do
    let(:service) {
      GSuiteService::Update.new(
        g_suite_id: g_suite.id,
        domain: g_suite.domain,
        verification_key: g_suite.verification_key
      )
    }

    it "sends 0 mailers" do
      service.run

      count = ActionMailer::Base.deliveries.count

      expect(count).to eql(0)
    end
  end

  context "when verification key is changed" do
    let(:service) {
      GSuiteService::Update.new(
        g_suite_id: g_suite.id,
        domain: g_suite.domain,
        verification_key: "new_key"
      )
    }

    it "puts it into configuring state" do
      original_aasm_state = g_suite.aasm_state

      g_suite_result = service.run

      expect(g_suite_result.aasm_state).to_not eql(original_aasm_state)
      expect(g_suite_result.aasm_state).to eql("configuring")
    end

    it "updates g suite" do
      original_verification_key = g_suite.verification_key

      g_suite_result = service.run

      expect(g_suite_result.verification_key).not_to eql(original_verification_key)
    end

    it "does not send a mailer" do
      expect do
        service.run
      end.to_not change(ActionMailer::Base.deliveries, :count)
    end

    context "when g_suite has created_by" do
      let_it_be(:user) { create(:user) }

      before do
        g_suite.created_by = user
        g_suite.save!
      end

      it "sends a mailer to each manager" do
        managers = g_suite.event.organizer_positions.where(role: :manager).includes(:user).map(&:user).map(&:email)

        expect do
          service.run
        end.to change(ActionMailer::Base.deliveries, :count).by(managers.size)

        mails = ActionMailer::Base.deliveries.last(managers.size)

        expect(mails.map(&:to)).to contain_exactly(*managers.map { |email| [email] })
        expect(mails.map(&:subject).uniq.sole).to include(g_suite.domain)
      end
    end
  end

  context "when domain is changed" do
    let(:updated_domain) { "newdomain.com" }
    let(:service) {
      GSuiteService::Update.new(
        g_suite_id: g_suite.id,
        domain: updated_domain,
        verification_key: g_suite.verification_key
      )
    }

    before do
      g_suite.mark_configuring!
    end

    it "changes domain and makes call to create domain" do
      expect(::Partners::Google::GSuite::CreateDomain).to receive(:new).with(domain: updated_domain).and_call_original

      expect(service.run.domain).to eql(updated_domain)
    end

    it "sends 1 mailer" do
      service.run

      mail = ActionMailer::Base.deliveries.last

      expect(mail.to).to eql(["hcb@hackclub.com"])
      expect(mail.subject).to include(updated_domain)
    end

    it "asks operations to remove the previous domain by hand" do
      original_domain = g_suite.domain

      service.run

      text = Nokogiri::HTML(ActionMailer::Base.deliveries.last.html_part.decoded).text.squish
      expect(text).to include("domain was changed from #{original_domain} to #{updated_domain}")
    end

    context "in production, with a stubbed Google client" do
      include ActiveJob::TestHelper

      let(:directory) do
        # Has a user and a group on every domain, so any deletion would be seen
        instance_double(
          Google::Apis::AdminDirectoryV1::DirectoryService,
          client_options: Google::Apis::ClientOptions.new,
          "authorization=": nil,
          insert_domain: nil,
          list_groups: Google::Apis::AdminDirectoryV1::Groups.new(groups: [Google::Apis::AdminDirectoryV1::Group.new(id: "group")]),
          list_users: Google::Apis::AdminDirectoryV1::Users.new(users: [Google::Apis::AdminDirectoryV1::User.new(id: "user")]),
          delete_group: nil,
          delete_user: nil,
          delete_org_unit: nil,
          delete_domain: nil
        )
      end
      let!(:account) { create(:g_suite_account, g_suite:) }

      before do
        g_suite.update!(remote_org_unit_id: "id:ou", remote_org_unit_path: "/Events/E1 G1")

        allow(Rails.env).to receive(:production?).and_return(true)
        allow(Google::Apis::AdminDirectoryV1::DirectoryService).to receive(:new).and_return(directory)
        allow(GsuiteService.instance).to receive(:authorize)
        allow(Credentials).to receive(:fetch).and_call_original
        allow(Credentials).to receive(:fetch).with(:GSUITE, :CUSTOMER_ID).and_return("customer")
      end

      def expect_nothing_deleted
        expect(directory).not_to have_received(:delete_group)
        expect(directory).not_to have_received(:delete_user)
        expect(directory).not_to have_received(:delete_org_unit)
        expect(directory).not_to have_received(:delete_domain)
        expect(GSuiteAccount.exists?(account.id)).to be(true)
      end

      it "creates the new domain and deletes nothing, even once queued jobs have run" do
        perform_enqueued_jobs { service.run }

        expect(directory).to have_received(:insert_domain).once.with("customer", have_attributes(domain_name: updated_domain))
        expect_nothing_deleted
        expect(g_suite.reload).to have_attributes(
          domain: updated_domain,
          remote_org_unit_id: "id:ou",
          remote_org_unit_path: "/Events/E1 G1"
        )
      end

      it "keeps the previous domain and deletes nothing when the new domain can't be created" do
        original_domain = g_suite.domain
        allow(directory).to receive(:insert_domain).and_raise(Google::Apis::ClientError.new("duplicate: Entity already exists.", status_code: 409))

        expect do
          perform_enqueued_jobs do
            expect { service.run }.to raise_error(Google::Apis::ClientError)
          end
        end.not_to change(ActionMailer::Base.deliveries, :count)

        expect_nothing_deleted
        expect(g_suite.reload).to have_attributes(domain: original_domain, aasm_state: "configuring", verification_key: "original_key")
      end
    end

    it "changes status back to creating and sets verification key to nil (even though it was attempted to be set)" do
      original_aasm_state = g_suite.aasm_state
      original_verification_key = g_suite.verification_key

      g_suite_result = service.run

      expect(g_suite_result.aasm_state).not_to eql(original_aasm_state)
      expect(g_suite_result.aasm_state).to eql("creating")
      expect(g_suite_result.verification_key).not_to eql(original_verification_key)
      expect(g_suite_result.verification_key).to eql(nil)
    end
  end

  context "when max account quota is changed" do
    let(:service) {
      GSuiteService::Update.new(
        g_suite_id: g_suite.id,
        domain: g_suite.domain,
        verification_key: g_suite.verification_key,
        max_accounts: 100
      )
    }

    it "updates max account quota" do
      expect do
        service.run
      end.to change { g_suite.reload.max_accounts }.to(100)
    end

    it "does not send a mailer" do
      expect do
        service.run
      end.to_not change(ActionMailer::Base.deliveries, :count)
    end
  end
end
