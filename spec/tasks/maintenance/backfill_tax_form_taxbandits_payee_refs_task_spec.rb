# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillTaxFormTaxbanditsPayeeRefsTask do
  let(:legal_entity) { create(:legal_entity, :person) }
  let(:submission_id) { "b2a54c3a-37de-4cd7-912c-fad5e8ac713b" }

  def listing(*records)
    { "WhcertificateRecords" => records }
  end

  before do
    allow(TaxbanditsService).to receive(:list_whcertificates).and_return(listing)
  end

  it "collects forms still holding a SubmissionId, including discarded and deleted ones" do
    holding = create(:tax_form, :sent, legal_entity:, external_id: submission_id)
    discarded = create(:tax_form, :sent, legal_entity:, external_id: SecureRandom.uuid, aasm_state: :discarded)
    deleted = create(:tax_form, :sent, legal_entity:, external_id: SecureRandom.uuid).tap(&:destroy)
    backfilled = create(:tax_form, :sent, legal_entity:)
    manual = create(:tax_form, :manual, :sent, legal_entity:, external_id: SecureRandom.uuid)

    expect(described_class.collection).to contain_exactly(holding, discarded, deleted)
    expect(described_class.collection).not_to include(backfilled, manual)
  end

  it "stores the form's public_id when TaxBandits has the submission under it" do
    form = create(:tax_form, :sent, legal_entity:, external_id: submission_id)
    allow(TaxbanditsService).to receive(:list_whcertificates).with(payee_ref: form.public_id)
                                                             .and_return(listing({ "SubmissionId" => submission_id.upcase }))

    described_class.process(form)

    expect(form.reload.external_id).to eq(form.public_id)
  end

  it "falls back to the legal entity's public_id, which HCB used as PayeeRef before #14242" do
    form = create(:tax_form, :sent, legal_entity:, external_id: submission_id)
    allow(TaxbanditsService).to receive(:list_whcertificates).with(payee_ref: legal_entity.public_id)
                                                             .and_return(listing({ "SubmissionId" => "other" }, { "SubmissionId" => submission_id }))

    described_class.process(form)

    expect(form.reload.external_id).to eq(legal_entity.public_id)
  end

  it "updates soft-deleted forms without restoring them" do
    form = create(:tax_form, :sent, legal_entity:, external_id: submission_id).tap(&:destroy)
    allow(TaxbanditsService).to receive(:list_whcertificates).with(payee_ref: form.public_id)
                                                             .and_return(listing({ "SubmissionId" => submission_id }))

    described_class.process(described_class.collection.find(form.id))

    form = Tax::Form.with_deleted.find(form.id)
    expect(form.external_id).to eq(form.public_id)
    expect(form).to be_deleted
  end

  it "reports, and leaves alone, a form TaxBandits can't match" do
    form = create(:tax_form, :sent, legal_entity:, external_id: submission_id)
    allow(TaxbanditsService).to receive(:list_whcertificates).and_return(listing({ "SubmissionId" => SecureRandom.uuid }))
    allow(Rails.error).to receive(:report)

    described_class.process(form)

    expect(form.reload.external_id).to eq(submission_id)
    expect(Rails.error).to have_received(:report).with(an_instance_of(described_class::Unmatched), hash_including(handled: true))
  end
end
