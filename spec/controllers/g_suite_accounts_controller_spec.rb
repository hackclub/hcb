# frozen_string_literal: true

require "rails_helper"

RSpec.describe GSuiteAccountsController do
  include SessionSupport

  describe "#unmanage" do
    let_it_be(:g_suite) { create(:g_suite) }
    let_it_be(:g_suite_account) { create(:g_suite_account, g_suite:) }

    def unmanage!(confirm: g_suite_account.address)
      put(:unmanage, params: { g_suite_account_id: g_suite_account.id, confirm: })
    end

    context "as a non-admin manager" do
      it "is not authorized" do
        user = g_suite.event.users.first
        create_session(user, verified: true)

        unmanage!

        expect(flash[:error]).to eq("You are not authorized to perform this action.")
        expect(GSuiteAccount.exists?(g_suite_account.id)).to be true
      end
    end

    context "as an admin without the feature flag" do
      it "is not authorized" do
        create_session(create(:user, :make_admin), verified: true)

        unmanage!

        expect(flash[:error]).to eq("You are not authorized to perform this action.")
        expect(GSuiteAccount.exists?(g_suite_account.id)).to be true
      end
    end

    context "as an admin with the feature flag" do
      before do
        admin = create(:user, :make_admin)
        Flipper.enable(:unmanage_gsuite_account, admin)
        create_session(admin, verified: true)
      end

      it "unmanages the account" do
        unmanage!

        expect(flash[:success]).to include(g_suite_account.address)
        expect(GSuiteAccount.exists?(g_suite_account.id)).to be false
      end

      it "does nothing when the confirmation doesn't match the address" do
        unmanage!(confirm: "wrong@example.com")

        expect(flash[:error]).to include(g_suite_account.address)
        expect(GSuiteAccount.exists?(g_suite_account.id)).to be true
      end
    end
  end

  describe "activity feed" do
    around { |example| PublicActivity.with_tracking { example.run } }

    let(:g_suite) { create(:g_suite, domain: "example.org", aasm_state: "verified") }
    let(:g_suite_account) { create(:g_suite_account, g_suite:, address: "jane@example.org") }
    let(:manager) { g_suite.event.users.first }

    before { create_session(manager, verified: true) }

    def activity(key) = PublicActivity::Activity.where(trackable: g_suite, key: "g_suite.#{key}").sole

    it "logs a deleted account on the domain, since the account is gone" do
      delete(:destroy, params: { id: g_suite_account.id })

      expect(GSuiteAccount.exists?(g_suite_account.id)).to be false
      expect(activity(:account_deleted)).to have_attributes(owner: manager, event_id: g_suite.event_id, parameters: { domain: "example.org", address: "jane@example.org" })
    end

    it "logs suspending and then unsuspending an account" do
      put(:toggle_suspension, params: { g_suite_account_id: g_suite_account.id })
      put(:toggle_suspension, params: { g_suite_account_id: g_suite_account.id })

      expect(activity(:account_suspended)).to have_attributes(owner: manager, parameters: { domain: "example.org", address: "jane@example.org" })
      expect(activity(:account_unsuspended)).to have_attributes(owner: manager, parameters: { domain: "example.org", address: "jane@example.org" })
    end

    it "doesn't log password resets" do
      put(:reset_password, params: { g_suite_account_id: g_suite_account.id })

      expect(PublicActivity::Activity.where(trackable: g_suite)).to be_empty
    end
  end

  describe "#bulk_upload" do
    render_views

    let_it_be(:g_suite) { create(:g_suite, domain: "event.example.com", aasm_state: "verified") }
    let(:event) { g_suite.event }
    let(:csv_file) do
      Rack::Test::UploadedFile.new(StringIO.new("first_name,last_name,address,backup_email\nJane,Doe,jane,jane@example.org"),
                                   "text/csv", original_filename: "accounts.csv")
    end

    def upload!(file = csv_file)
      post(:bulk_upload, params: { event_id: event.slug, csv_file: file })
    end

    context "as a non-admin manager" do
      it "is not authorized" do
        create_session(event.users.first, verified: true)

        expect { upload! }.not_to have_enqueued_job(GSuite::BulkCreateAccountsJob)
        expect(flash[:error]).to eq("You are not authorized to perform this action.")
      end
    end

    context "as an admin" do
      before { create_session(create(:user, :make_admin), verified: true) }

      it "queues the accounts and redirects to the Google Workspace page" do
        expect { upload! }.to have_enqueued_job(GSuite::BulkCreateAccountsJob)

        expect(response).to redirect_to(event_g_suite_overview_path(event_id: event.slug))
        expect(flash[:success]).to include("Creating 1 Google Workspace account")
      end

      it "asks for a file when none is given" do
        upload!(nil)

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("Please select a CSV file to upload")
      end

      it "asks for a file when given a string instead of one" do
        upload!("first_name,last_name,address,backup_email")

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("Please select a CSV file to upload")
      end

      it "shows what's wrong with the CSV" do
        file = Rack::Test::UploadedFile.new(StringIO.new("first_name,last_name\nJane,Doe"), "text/csv", original_filename: "accounts.csv")

        expect { upload!(file) }.not_to have_enqueued_job(GSuite::BulkCreateAccountsJob)

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("Missing required headers: address, backup_email")
      end

      it "is not authorized before the domain is verified" do
        g_suite.update_column(:aasm_state, "configuring")

        expect { upload! }.not_to have_enqueued_job(GSuite::BulkCreateAccountsJob)
        expect(flash[:error]).to eq("You are not authorized to perform this action.")
      end

      it "is not authorized once the domain is revoked" do
        GSuite::Revocation.create!(g_suite:, reason: :invalid_dns).mark_revoked!

        expect { upload! }.not_to have_enqueued_job(GSuite::BulkCreateAccountsJob)
        expect(flash[:error]).to eq("You are not authorized to perform this action.")
      end
    end
  end

end
