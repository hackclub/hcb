# frozen_string_literal: true

require "rails_helper"

RSpec.describe Tax::Form, type: :model do
  let_it_be(:legal_entity) { create(:legal_entity, :person) }

  def w9_submission(tin: "123456789", tin_type: "SSN")
    {
      "FormType" => "FormW9",
      "FormW9"   => {
        "FormData" => {
          "TINType" => tin_type,
          "TIN"     => tin,
          "Address" => {
            "Address1" => "1 Main St",
            "City"     => "New York",
            "State"    => "NY",
            "ZipCd"    => "10001",
            "Country"  => "US"
          }
        }
      }
    }
  end

  describe "#import_taxbandits_data" do
    let_it_be(:form) { create(:tax_form, :sent, legal_entity:) }

    before do
      allow(TaxbanditsService).to receive(:get_submission).and_return(w9_submission)
    end

    it "stores a fingerprint of the TIN rather than the TIN itself" do
      form.mark_completed!

      expect(form.reload.tin_hash).to be_present
      expect(form.tin_hash).not_to include("123456789")
      expect(form.attributes.values.map(&:to_s)).not_to include(a_string_including("123456789"))
    end

    it "stores the entity type so no later request has to re-fetch the submission" do
      form.mark_completed!

      expect(form.reload.entity_type).to eq("person")
      expect(form.form_type).to eq("W9")
      expect(form.address_city).to eq("New York")
    end

    it "records a business W-9 as a business" do
      allow(TaxbanditsService).to receive(:get_submission).and_return(w9_submission(tin_type: "EIN"))

      form.mark_completed!

      expect(form.reload.entity_type).to eq("business")
    end

    it "records an ITIN W-9 as an individual, fingerprinted like an SSN" do
      allow(TaxbanditsService).to receive(:get_submission).and_return(w9_submission(tin_type: "ITIN"))
      form.mark_completed!

      allow(TaxbanditsService).to receive(:get_submission).and_return(w9_submission(tin_type: "SSN"))
      ssn_form = create(:tax_form, :sent, legal_entity: create(:legal_entity, :person))
      ssn_form.mark_completed!

      expect(form.reload.entity_type).to eq("person")
      expect(legal_entity.reload.tin_hash).to eq(form.tin_hash)
      expect(form.tin_hash).to eq(ssn_form.reload.tin_hash)
    end

    it "copies the fingerprint onto a legal entity that has none" do
      form.mark_completed!

      expect(legal_entity.reload.tin_hash).to eq(form.reload.tin_hash)
    end

    it "does not let a form of the wrong entity type claim the legal entity's TIN" do
      # A business W-9 filed against a personal legal entity: the fingerprint lands
      # on the form, but must not become the personal entity's identity.
      allow(TaxbanditsService).to receive(:get_submission).and_return(w9_submission(tin_type: "EIN"))

      form.mark_completed!

      expect(form.reload.tin_hash).to be_present
      expect(legal_entity.reload.tin_hash).to be_nil
      expect(legal_entity).not_to be_payable
    end

    it "fingerprints the same taxpayer identically across two forms" do
      form.mark_completed!

      other = create(:tax_form, :sent, legal_entity: create(:legal_entity, :person))
      other.mark_completed!

      expect(other.reload.tin_hash).to eq(form.reload.tin_hash)
    end

    it "namespaces a foreign TIN by its country of residence, not its mailing address" do
      w8 = {
        "FormType"  => "FormW8BEN",
        "FormW8Ben" => {
          "FormData" => {
            "USTIN"            => nil,
            "ForeignTIN"       => "FTIN123",
            "PermanentAddress" => { "Country" => "DE" },
            "MailAdd"          => { "Address1" => "1 Fwd St", "City" => "New York", "State" => "NY", "ZipCd" => "10001", "Country" => "US" }
          }
        }
      }
      allow(TaxbanditsService).to receive(:get_submission).and_return(w8)

      form.mark_completed!
      de_hash = form.reload.tin_hash

      other = create(:tax_form, :sent, legal_entity: create(:legal_entity, :person))
      allow(TaxbanditsService).to receive(:get_submission).and_return(
        w8.deep_merge("FormW8Ben" => { "FormData" => { "PermanentAddress" => { "Country" => "GB" } } })
      )
      other.mark_completed!

      expect(de_hash).to be_present
      expect(de_hash).not_to eq(other.reload.tin_hash)
    end

    it "leaves the fingerprint nil when a foreign TIN has no determinable country" do
      w8 = {
        "FormType"  => "FormW8BEN",
        "FormW8Ben" => {
          "FormData" => {
            "USTIN"      => nil,
            "ForeignTIN" => "FTIN123",
            "MailAdd"    => { "Address1" => "1 St", "City" => "Berlin", "ZipCd" => "10115", "Country" => nil }
          }
        }
      }
      allow(TaxbanditsService).to receive(:get_submission).and_return(w8)

      form.mark_completed!

      expect(form.reload.tin_hash).to be_nil
    end

    it "completes the form with a nil fingerprint when TaxBandits returns a masked TIN" do
      allow(TaxbanditsService).to receive(:get_submission).and_return(w9_submission(tin: "XXX-XX-3233"))
      expect(Rails.error).to receive(:report).with(an_instance_of(Tax::IdentificationNumber::Hasher::MaskedTinError))

      form.mark_completed!

      expect(form.reload).to be_completed
      expect(form.tin_hash).to be_nil
      expect(form.entity_type).to eq("person")
      expect(form.address_city).to eq("New York")
      expect(legal_entity.reload.tin_hash).to be_nil
    end

    it "does not put a TIN in the error it raises when the import fails" do
      allow(TaxbanditsService).to receive(:get_submission).and_raise("upstream said 123456789")

      expect { form.mark_completed! }.to raise_error(Tax::Form::ImportError) do |error|
        expect(error.message).not_to include("123456789")
        expect(error.cause).to be_nil
      end
    end
  end

  describe "a manually entered form" do
    let_it_be(:form) { create(:tax_form, :manual, :sent, legal_entity:) }

    it "never contacts TaxBandits to sync" do
      expect(TaxbanditsService).not_to receive(:get_status)

      form.sync_with_taxbandits
    end

    it "never contacts TaxBandits to import on completion" do
      expect(TaxbanditsService).not_to receive(:get_submission)

      form.mark_completed!

      expect(form.reload).to be_completed
    end

    it "has no masked TIN to show" do
      expect(TaxbanditsService).not_to receive(:get_list_entry)

      expect(form.masked_tin).to be_nil
    end
  end

  describe "a discarded form" do
    let_it_be(:form) { create(:tax_form, :completed, legal_entity:, aasm_state: :discarded) }

    it "never contacts TaxBandits to sync" do
      expect(TaxbanditsService).not_to receive(:get_submission)
      expect(TaxbanditsService).not_to receive(:get_status)

      expect { form.sync_with_taxbandits }.not_to(change { form.reload.attributes })
    end

    it "never contacts TaxBandits for its PDF" do
      expect(TaxbanditsService).not_to receive(:get_submission)

      expect(form.pdf_content).to be_nil
    end
  end

  describe "#masked_tin" do
    let_it_be(:form) { create(:tax_form, :completed, legal_entity:) }

    it "returns the mask TaxBandits already applied" do
      allow(TaxbanditsService).to receive(:get_list_entry).and_return({ "TIN" => "XXXXX6789" })

      expect(form.masked_tin).to eq("XXXXX6789")
    end

    it "masks a TIN that TaxBandits returned unmasked" do
      allow(TaxbanditsService).to receive(:get_list_entry).and_return({ "TIN" => "123456789" })

      expect(form.masked_tin).to eq("XXXXX6789")
    end

    it "reads from TaxBandits only once per form" do
      allow(TaxbanditsService).to receive(:get_list_entry).and_return({ "TIN" => "XXXXX6789" })

      3.times { form.masked_tin }

      expect(TaxbanditsService).to have_received(:get_list_entry).once
    end
  end

  describe "#pdf_content" do
    let_it_be(:form) { create(:tax_form, :completed, legal_entity:) }

    def stub_pdf(pdf, submission: w9_submission)
      submission[submission["FormType"]]["PdfUrl"] = "https://bucket.s3.amazonaws.com/forms/form.pdf"
      allow(TaxbanditsService).to receive(:get_submission).and_return(submission)

      allow(Credentials).to receive(:fetch).and_call_original
      allow(Credentials).to receive(:fetch).with(:TAXBANDITS, :PDF_KEY).and_return(Base64.strict_encode64("k" * 32))

      object = double(get: double(body: StringIO.new(pdf)))
      allow(described_class).to receive(:taxbandits_s3_bucket).and_return(double(object:))
    end

    it "serves the PDF from TaxBandits' bucket" do
      stub_pdf("%PDF-1.4 a form")

      expect(form.pdf_content).to eq("%PDF-1.4 a form")
    end

    it "is nil until TaxBandits has a PDF" do
      allow(TaxbanditsService).to receive(:get_submission).and_return(w9_submission)

      expect(form.pdf_content).to be_nil
    end
  end

  describe "TIN immutability" do
    it "refuses to change a fingerprint once it is set" do
      form = create(:tax_form, :completed, legal_entity:, tin_hash: "abc")

      form.tin_hash = "def"

      expect(form).not_to be_valid
      expect(form.errors[:tin_hash]).to include("cannot change once set")
    end
  end
  describe "tin_verified" do
    let_it_be(:form) { create(:tax_form, :sent) }

    it "follows a successful TaxBandits TIN match" do
      form.update!(taxbandits_tin_matching_status: :success)

      expect(form).to be_tin_verified
    end

    it "is cleared by a failed TIN match" do
      form.update!(taxbandits_tin_matching_status: :success)
      form.update!(taxbandits_tin_matching_status: :failed)

      expect(form).not_to be_tin_verified
    end

    it "is left alone when the TIN-match status doesn't change" do
      form.update!(tin_verified: true)
      form.update!(taxbandits_status: :opened)

      expect(form).to be_tin_verified
    end

    it "starts out unverified for a form collected through TaxBandits" do
      expect(create(:tax_form)).not_to be_tin_verified
    end
  end

  describe "which legal entities can hold a form" do
    let_it_be(:event) { create(:event) }
    let_it_be(:managed) { create(:legal_entity, :person, managing_event: event) }

    it "can't start a payee's form on a managed legal entity" do
      form = build(:tax_form, legal_entity: managed)

      expect(form).not_to be_valid
      expect(form.errors[:legal_entity]).to include("is managed, so it can only hold tax forms entered by its organization")
    end

    it "keeps a form the organization entered on the managed legal entity" do
      form = build(:tax_form, :manual, legal_entity: managed, source: :manual)

      expect(form).to be_valid
    end

    it "can't hold any form once linked" do
      user = create(:user)
      create(:payee, event:, legal_entity: managed, email: user.email)
      managed.link_tax_legal_entity!(user.personal_legal_entity)

      form = build(:tax_form, :manual, legal_entity: managed, source: :manual)

      expect(form).not_to be_valid
      expect(form.errors[:legal_entity]).to include("takes its tax information from another legal entity")
    end
  end

  describe "PayeeRef uniqueness" do
    before { create(:tax_form, :sent, legal_entity:, external_id: "tfm_abCdEf") }

    it "doesn't let two live forms hold PayeeRefs that differ only by case" do
      expect { create(:tax_form, :sent, legal_entity:, external_id: "tfm_ABcDeF") }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it "ignores discarded forms" do
      expect { create(:tax_form, :sent, legal_entity:, external_id: "tfm_ABcDeF", aasm_state: :discarded) }.not_to raise_error
    end
  end

  describe "#taxbandits_payee_ref" do
    it "is the PayeeRef the form holds" do
      form = create(:tax_form, :completed, legal_entity:, external_id: "PAYEE-42")

      expect(form.taxbandits_payee_ref).to eq("PAYEE-42")
    end

    it "is used as is, even when TaxBandits assigned it and it looks like a SubmissionId" do
      form = create(:tax_form, :completed, legal_entity:, external_id: "b2a54c3a-37de-4cd7-912c-fad5e8ac713b")

      expect(form.taxbandits_payee_ref).to eq("b2a54c3a-37de-4cd7-912c-fad5e8ac713b")
    end

    it "is nil for a manually entered form" do
      form = create(:tax_form, :manual, :completed, legal_entity:)

      expect(form.taxbandits_payee_ref).to be_nil
    end

    it "is what TaxBandits is asked about" do
      form = create(:tax_form, :sent, legal_entity:, external_id: "PAYEE-42")
      allow(TaxbanditsService).to receive(:get_status).and_return({ "FormStatus" => "OPENED" })

      form.sync_with_taxbandits

      expect(TaxbanditsService).to have_received(:get_submission).with("PAYEE-42")
      expect(TaxbanditsService).to have_received(:get_status).with("PAYEE-42")
      expect(form.reload).to be_taxbandits_opened
    end
  end

  describe "#generate_taxbandits_payee_ref" do
    it "is the form's id, prefixed with whcert_" do
      expect(build(:tax_form, legal_entity:, id: 812).generate_taxbandits_payee_ref).to eq("whcert_812")
    end

    it "raises for an unsaved form" do
      expect { build(:tax_form, legal_entity:).generate_taxbandits_payee_ref }.to raise_error(ArgumentError)
    end
  end

  describe "#send!" do
    it "creates the certificate under a PayeeRef made from the form's id, and records it" do
      form = create(:tax_form, legal_entity:)
      allow(TaxbanditsService).to receive(:create_whcertificate).and_return({ "Url" => "https://example.com/sign?whid=1", "SubmissionId" => "b2a54c3a-37de-4cd7-912c-fad5e8ac713b" })

      form.send!

      expect(TaxbanditsService).to have_received(:create_whcertificate).with(id: form.generate_taxbandits_payee_ref, name: legal_entity.name)
      expect(form.reload).to have_attributes(external_id: form.generate_taxbandits_payee_ref, aasm_state: "sent")
    end
  end
end
