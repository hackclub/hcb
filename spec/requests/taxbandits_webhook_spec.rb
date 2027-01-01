# frozen_string_literal: true

require "rails_helper"

RSpec.describe "POST /taxbandits/webhook", type: :request do
  let(:legal_entity) { create(:legal_entity, :person) }

  before do
    allow(Credentials).to receive(:fetch).and_call_original
    allow(Credentials).to receive(:fetch).with(:TAXBANDITS, :CLIENT_ID).and_return("client-id")
    allow(Credentials).to receive(:fetch).with(:TAXBANDITS, :CLIENT_SECRET).and_return("client-secret")
    allow_any_instance_of(Tax::Form).to receive(:sync_with_taxbandits)
  end

  def post_webhook(payee_ref:, submission_id: SecureRandom.uuid)
    time_stamp = Time.current.to_i.to_s
    signature = Base64.strict_encode64(OpenSSL::HMAC.digest("sha256", "client-secret", "client-id\n#{time_stamp}"))

    post "/taxbandits/webhook",
         params: { FormType: "FORMW9", FormW9: { PayeeRef: payee_ref, SubmissionId: submission_id, W9Status: "COMPLETED" } }.to_json,
         headers: {
           "CONTENT_TYPE" => "application/json",
           "REMOTE_ADDR"  => TaxbanditsController::TAXBANDITS_IP,
           "TimeStamp"    => time_stamp,
           "Signature"    => signature
         }
  end

  it "syncs the form whose PayeeRef it names" do
    form = create(:tax_form, :sent, legal_entity:, external_id: "PAYEE-42")
    synced = []
    allow_any_instance_of(Tax::Form).to receive(:sync_with_taxbandits) { |f| synced << f }

    post_webhook(payee_ref: "PAYEE-42")

    expect(response).to have_http_status(:ok)
    expect(synced).to eq([form])
  end

  it "syncs a form sent under a PayeeRef made from its id" do
    form = create(:tax_form, legal_entity:).tap(&:send!)
    synced = []
    allow_any_instance_of(Tax::Form).to receive(:sync_with_taxbandits) { |f| synced << f }

    post_webhook(payee_ref: form.generate_taxbandits_payee_ref)

    expect(synced).to eq([form])
  end

  it "matches on PayeeRef only, not SubmissionId" do
    submission_id = SecureRandom.uuid
    create(:tax_form, :sent, legal_entity:, external_id: submission_id)
    synced = []
    allow_any_instance_of(Tax::Form).to receive(:sync_with_taxbandits) { |f| synced << f }

    post_webhook(payee_ref: "tfm_unknown", submission_id:)

    expect(response).to have_http_status(:ok)
    expect(synced).to be_empty
  end

  it "ignores a certificate HCB doesn't have" do
    create(:tax_form, :sent, legal_entity:, external_id: "PAYEE-42")
    synced = []
    allow_any_instance_of(Tax::Form).to receive(:sync_with_taxbandits) { |f| synced << f }

    post_webhook(payee_ref: "PAYEE-99")

    expect(response).to have_http_status(:ok)
    expect(synced).to be_empty
  end
end
