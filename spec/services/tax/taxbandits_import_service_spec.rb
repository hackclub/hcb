# frozen_string_literal: true

require "rails_helper"

RSpec.describe Tax::TaxbanditsImportService do
  let(:payee_ref) { "TB-PAYEE-1" }

  def w9_submission(tin: "123456789", tin_type: "SSN", status: "COMPLETED", tin_match: "SUCCESS", classification: "Individual")
    {
      "FormType" => "FormW9",
      "FormW9"   => {
        "PayeeRef"    => payee_ref,
        "W9Status"    => status,
        "StatusTs"    => "2026-12-01 10:00:00 -05:00",
        "TINMatching" => { "Status" => tin_match },
        "FormData"    => {
          "TINType"                  => tin_type,
          "TIN"                      => tin,
          "FederalTaxClassification" => classification,
          "Address"                  => { "Address1" => "1 Main St", "City" => "New York", "State" => "NY", "ZipCd" => "10001", "Country" => "US" }
        }
      }
    }
  end

  let(:submission) { w9_submission }

  before do
    allow(Tax::IdentificationNumber::Hasher).to receive(:kms_key_id).and_return(nil)
    allow(TaxbanditsService).to receive(:get_submission).with(payee_ref).and_return(submission)
  end

  def run(**args)
    described_class.new(payee_ref:, **args).run
  end

  describe ".unlinked_certificates" do
    it "leaves out certificates HCB already has a form for, even a deleted one" do
      create(:tax_form, :completed, legal_entity: create(:legal_entity, :person), external_id: "ON-HCB")
      create(:tax_form, :completed, legal_entity: create(:legal_entity, :person), external_id: "DELETED").destroy
      allow(TaxbanditsService).to receive(:list_whcertificates).and_return(
        "WhcertificateRecords" => [
          { "PayeeRef" => "ON-HCB", "FormType" => "FormW9" },
          { "PayeeRef" => "DELETED", "FormType" => "FormW9" },
          { "PayeeRef" => "NEW", "FormType" => "FORMW8BEN", "Email" => " Ada@Example.com ", "NmOfIndividual" => "Ada Lovelace", "Status" => "COMPLETED" }
        ],
        "Pagination"           => { "Page" => 2, "TotalPages" => 3 }
      )

      page = described_class.unlinked_certificates(status: "COMPLETED", page: 2)

      expect(page.certificates.map(&:payee_ref)).to eq(["NEW"])
      expect(page.certificates.first).to have_attributes(email: "ada@example.com", name: "Ada Lovelace", form_type: "W8BEN", kind: :person)
      expect(page).to have_attributes(page: 2, total_pages: 3, already_on_hcb_count: 2)
    end
  end

  describe "a personal form" do
    it "goes on the existing user's personal legal entity, completed and without emailing anyone" do
      user = create(:user, email: "ada@example.com")

      result = nil
      expect { result = run(email: "ada@example.com") }.not_to have_enqueued_mail

      expect(result.legal_entity).to eq(user.personal_legal_entity)
      expect(result.form).to have_attributes(
        source: "taxbandits_import", external_service: "taxbandits", external_id: payee_ref,
        aasm_state: "completed", form_type: "W9", entity_type: "person",
        taxbandits_status: "completed", taxbandits_tin_matching_status: "success", tin_verified: true
      )
      expect(result.form.completed_at).to eq(Time.zone.parse("2026-12-01 10:00:00 -05:00"))
      expect(result.form.tin_hash).to be_present
      expect(result.legal_entity.reload.tin_hash).to eq(result.form.tin_hash)
    end

    it "creates the user when no one has the email" do
      result = run(email: "new@example.com")

      user = User.find_by(email: "new@example.com")
      expect(result.legal_entity).to eq(user.personal_legal_entity)
    end

    it "goes on the user the admin picked" do
      user = create(:user)

      expect(run(user:).legal_entity).to eq(user.personal_legal_entity)
    end

    it "refuses to create a business for it" do
      user = create(:user)

      expect { run(user:, new_legal_entity_name: "Ada LLC") }.to raise_error(described_class::ValidationError, /personal legal entity/)
      expect(Tax::Form.count).to eq(0)
    end
  end

  describe "a business form" do
    let(:submission) { w9_submission(tin: "121234567", tin_type: "EIN", classification: "LLC") }
    let(:user) { create(:user) }

    it "goes on a new business legal entity" do
      result = run(user:, new_legal_entity_name: "Ada LLC")

      expect(result.legal_entity).to have_attributes(name: "Ada LLC", entity_type: "business", users: [user])
      expect(result.form).to have_attributes(entity_type: "business", legal_entity: result.legal_entity)
    end

    it "goes on one of the user's business legal entities" do
      business = create(:legal_entity, :business, users: [user])

      expect(run(user:, legal_entity: business).legal_entity).to eq(business)
    end

    it "makes the admin choose when they haven't" do
      expect { run(user:) }.to raise_error(described_class::ValidationError, /choose one/)
    end

    it "refuses a legal entity of another type" do
      expect { run(user:, legal_entity: user.personal_legal_entity) }.to raise_error(described_class::ValidationError, /is a person legal entity/)
    end

    it "refuses someone else's legal entity" do
      stranger = create(:legal_entity, :business, users: [create(:user)])

      expect { run(user:, legal_entity: stranger) }.to raise_error(described_class::ValidationError, /isn't one of/)
    end

    it "refuses a legal entity with a different TIN" do
      business = create(:legal_entity, :business, users: [user], tin_hash: "someone-else")

      expect { run(user:, legal_entity: business) }.to raise_error(described_class::ValidationError, /doesn't match/)
      expect(Tax::Form.count).to eq(0)
    end
  end

  it "refuses a certificate that isn't completed" do
    allow(TaxbanditsService).to receive(:get_submission).and_return(w9_submission(status: "OPENED"))

    expect { run(email: "ada@example.com") }.to raise_error(described_class::ValidationError, /only completed/)
    expect(User.find_by(email: "ada@example.com")).to be_nil
  end

  it "refuses a certificate that's already on HCB" do
    existing = create(:tax_form, :completed, legal_entity: create(:legal_entity, :person), external_id: payee_ref)

    expect { run(email: "ada@example.com") }.to raise_error(described_class::DuplicateError) { |e| expect(e.existing_form).to eq(existing) }
  end

  it "refuses a TIN that belongs to a banned legal entity" do
    first = run(email: "ada@example.com")
    first.legal_entity.update!(banned_reason: "fraud")
    first.form.mark_discarded!

    expect { run(email: "ada@example.com") }.to raise_error(described_class::ValidationError, /banned/)
  end
end
