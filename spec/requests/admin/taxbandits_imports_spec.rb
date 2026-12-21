# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::TaxbanditsImports", type: :request do
  let(:admin) { create(:user, :make_admin) }
  let(:payee_ref) { "TB-PAYEE-1" }
  let(:record) do
    { "PayeeRef" => payee_ref, "FormType" => "FormW9", "TINType" => "SSN", "Status" => "COMPLETED",
      "Line1Nm" => "Ada Lovelace", "Email" => "ada@example.com", "TIN" => "XXX-XX-6789"
}
  end
  let(:submission) do
    {
      "FormType" => "FormW9",
      "FormW9"   => {
        "W9Status" => "COMPLETED",
        "FormData" => {
          "TINType" => "SSN", "TIN" => "123456789",
          "Address" => { "Address1" => "1 Main St", "City" => "New York", "State" => "NY", "ZipCd" => "10001", "Country" => "US" }
        }
      }
    }
  end

  before do
    admin_session = create(:user_session, user: admin, verified: true, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(admin_session)

    allow(Tax::IdentificationNumber::Hasher).to receive(:kms_key_id).and_return(nil)
    allow(TaxbanditsService).to receive(:list_whcertificates).and_return("WhcertificateRecords" => [record], "Pagination" => { "Page" => 1, "TotalPages" => 1 })
    allow(TaxbanditsService).to receive(:get_list_entry).with(payee_ref).and_return(record)
    allow(TaxbanditsService).to receive(:get_submission).with(payee_ref).and_return(submission)
  end

  it "lists certificates HCB doesn't have, without their TINs" do
    get admin_taxbandits_imports_path

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Ada Lovelace", payee_ref)
    expect(response.body).not_to include("6789")
  end

  it "offers the user TaxBandits has the email of" do
    user = create(:user, email: "ada@example.com")

    get new_admin_taxbandits_import_path(payee_ref:)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Attaching to", user.email)
  end

  it "asks for a user when TaxBandits has no email" do
    record["Email"] = nil

    get new_admin_taxbandits_import_path(payee_ref:)

    expect(response.body).to include("has no email for this certificate")
    expect(response.body).not_to include("Legal entity")
  end

  it "imports onto the chosen user's personal legal entity" do
    user = create(:user)

    post admin_taxbandits_imports_path, params: { payee_ref:, user_id: user.id }

    form = Tax::Form.find_by!(external_id: payee_ref)
    expect(form).to have_attributes(source: "taxbandits_import", legal_entity: user.personal_legal_entity)
    expect(response).to redirect_to(legal_entity_path(user.personal_legal_entity))
  end

  it "creates the user with the email TaxBandits has, ignoring any posted email" do
    post admin_taxbandits_imports_path, params: { payee_ref:, email: "attacker@example.com" }

    expect(User.find_by(email: "ada@example.com")).to be_present
    expect(User.find_by(email: "attacker@example.com")).to be_nil
  end

  it "sends the admin back with the reason when the import is refused" do
    user = create(:user)

    post admin_taxbandits_imports_path, params: { payee_ref:, user_id: user.id, legal_entity_id: "new", new_legal_entity_name: "Ada LLC" }

    expect(response).to redirect_to(new_admin_taxbandits_import_path(payee_ref:, user_id: user.id))
    expect(flash[:error]).to include("personal legal entity")
    expect(Tax::Form.count).to eq(0)
  end

  it "renders in the sidebar layout too" do
    Flipper.enable(Admin::SidebarLayout::FLAG, admin)
    create(:user, email: "ada@example.com")

    get admin_taxbandits_imports_path
    expect(response).to have_http_status(:ok)

    get new_admin_taxbandits_import_path(payee_ref:)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Attaching to")
  end

  context "when signed in as an auditor" do
    let(:admin) { create(:user, :make_auditor) }

    it "doesn't let them import" do
      post admin_taxbandits_imports_path, params: { payee_ref: }

      expect(response).to redirect_to(root_path)
      expect(Tax::Form.count).to eq(0)
    end
  end
end
