# frozen_string_literal: true

require "rails_helper"

RSpec.describe GSuiteAccountsController do
  include SessionSupport

  describe "#unmanage" do
    let(:g_suite) { create(:g_suite) }
    let(:g_suite_account) { create(:g_suite_account, g_suite:) }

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

  describe "bulk upload" do
    render_views

    let(:g_suite) { create(:g_suite) }
    let(:event) { g_suite.event }
    let(:csv_file) do
      Rack::Test::UploadedFile.new(
        StringIO.new("first_name,last_name,address,backup_email\nJane,Doe,jane,jane@example.com\n"),
        "text/csv",
        original_filename: "accounts.csv"
      )
    end

    before do
      allow_any_instance_of(::Partners::Google::GSuite::OrgUnit).to receive(:run)
        .and_return(double("remoteOrgUnit", org_unit_id: "id:1234", org_unit_path: "/Events/test"))
      allow_any_instance_of(::Partners::Google::GSuite::CreateUser).to receive(:run).and_return(true)
    end

    context "as a non-admin manager" do
      before { create_session(event.users.first, verified: true) }

      it "can't view the form" do
        get(:bulk_upload_form, params: { event_id: event.slug })

        expect(flash[:error]).to eq("You are not authorized to perform this action.")
      end

      it "can't download the template" do
        get(:bulk_upload_template, params: { event_id: event.slug })

        expect(flash[:error]).to eq("You are not authorized to perform this action.")
      end

      it "can't upload" do
        expect do
          post(:bulk_upload, params: { event_id: event.slug, csv_file: })
        end.not_to change(GSuiteAccount, :count)

        expect(flash[:error]).to eq("You are not authorized to perform this action.")
      end
    end

    context "as an admin" do
      before { create_session(create(:user, :make_admin), verified: true) }

      it "renders the form" do
        get(:bulk_upload_form, params: { event_id: event.slug })

        expect(response).to have_http_status(:ok)
      end

      it "downloads the template" do
        get(:bulk_upload_template, params: { event_id: event.slug })

        expect(response).to have_http_status(:ok)
        expect(response.headers["Content-Type"]).to include("text/csv")
        expect(response.body.lines.first.strip).to eq("first_name,last_name,address,backup_email")
      end

      it "creates the accounts" do
        expect do
          post(:bulk_upload, params: { event_id: event.slug, csv_file: })
        end.to change(g_suite.accounts, :count).by(1)

        expect(response).to redirect_to(event_g_suite_overview_path(event_id: event.slug))
        expect(flash[:success]).to eq("1 Google Workspace account created.")
      end

      it "shows an error when no file is uploaded" do
        post(:bulk_upload, params: { event_id: event.slug })

        expect(response).to have_http_status(:unprocessable_content)
        expect(flash[:error]).to eq("Please select a CSV file to upload")
      end

      it "shows validation errors" do
        bad_file = Rack::Test::UploadedFile.new(
          StringIO.new("first_name,last_name\nJane,Doe\n"), "text/csv", original_filename: "accounts.csv"
        )

        expect do
          post(:bulk_upload, params: { event_id: event.slug, csv_file: bad_file })
        end.not_to change(GSuiteAccount, :count)

        expect(response).to have_http_status(:unprocessable_content)
        expect(flash[:error]).to eq("Missing required headers: address, backup_email")
      end
    end
  end

end
