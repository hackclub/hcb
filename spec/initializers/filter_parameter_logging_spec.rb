# frozen_string_literal: true

require "rails_helper"

RSpec.describe "filter_parameters" do
  def request_for(path)
    ActionDispatch::Request.new(Rails.application.env_config.merge(Rack::MockRequest.env_for(path)))
  end

  let(:secret) { "eyJfcmFpbHMiOnt9fQ==--abc123" }
  let(:upload_url) { "https://hcb.hackclub.com/hcb/abc/attach_receipt?s=#{CGI.escape(secret)}" }
  let(:filtered_upload_url) { "https://hcb.hackclub.com/hcb/abc/attach_receipt?s=[FILTERED]" }

  it "filters static bearer-shaped values from logged request parameters" do
    canary = "hcb_amcp_#{'f' * 64}"
    body = { params: { arguments: { query: canary }, metadata: [canary] } }.to_json
    env = Rack::MockRequest.env_for("/admin/mcp", method: "POST", "CONTENT_TYPE" => "application/json", input: body)
    request = ActionDispatch::Request.new(Rails.application.env_config.merge(env))

    expect(request.filtered_parameters.fetch("params")).to eq("arguments" => { "query" => "[FILTERED]" }, "metadata" => ["[FILTERED]"])
    expect(request.request_parameters.dig("params", "arguments", "query")).to eq(canary)
  end

  it "filters the signed ID in `s`, and not other params containing an s" do
    request = request_for("/hcb/abc/attach_receipt?#{{ s: secret, status: "open", sort: "date" }.to_query}")

    expect(request.filtered_parameters).to eq("s" => "[FILTERED]", "status" => "open", "sort" => "date")
    expect(request.filtered_path).to eq("/hcb/abc/attach_receipt?s=[FILTERED]&sort=date&status=open")
  end

  %w[return_to landing_page referrer].each do |param|
    it "filters `s` out of a URL in `#{param}`" do
      request = request_for("/?#{{ param => "#{upload_url}&status=open" }.to_query}")

      expect(request.filtered_parameters).to eq(param => "#{filtered_upload_url}&status=open")
      expect(request.filtered_path).to end_with("attach_receipt%3Fs%3D[FILTERED]%26status%3Dopen")
      # Only the logged copy changes
      expect(request.params[param]).to eq("#{upload_url}&status=open")
    end
  end

  it "filters all of `s` in a percent-encoded URL, up to an encoded fragment" do
    path = request_for("/?#{{ return_to: "#{upload_url}#upload" }.to_query}").filtered_path

    expect(path).to end_with("attach_receipt%3Fs%3D[FILTERED]%23upload")
  end

  it "leaves URLs without `s` alone" do
    url = "https://hcb.hackclub.com/my/inbox?status=open&cards=1"

    expect(request_for("/?#{{ return_to: url }.to_query}").filtered_parameters).to eq("return_to" => url)
  end

  it "doesn't raise on a value that isn't valid UTF-8" do
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)

    expect(filter.filter("return_to" => "/?s=\xff")).to eq("return_to" => "/?s=[FILTERED]")
  end

  describe "sign-in codes and transfer details" do
    let(:filter) { ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters) }

    # From the models, so a new field that isn't filtered fails here.
    recipient_fields = [
      LegalEntity::PayoutMethod::AchTransfer, LegalEntity::PayoutMethod::Wire, LegalEntity::PayoutMethod::WiseTransfer
    ].flat_map(&:permitted_attributes).map(&:to_s) - %w[recipient_country currency]

    (recipient_fields + %w[
      login_code backup_code code
      bank_name branch_number institution_number address_zip recipient_information
    ]).uniq.each do |key|
      it "filters `#{key}`" do
        expect(filter.filter(key => "x", "form" => { key => "x" })).to eq(key => "[FILTERED]", "form" => { key => "[FILTERED]" })
      end
    end

    it "filters codes and bank details in form and JSON bodies" do
      params = { _sudo: { login_code: "123-456", submit_method: "email" }, wire: { account_number: "123", memo: "Rent" } }
      filtered = {
        "_sudo" => { "login_code" => "[FILTERED]", "submit_method" => "email" },
        "wire"  => { "account_number" => "[FILTERED]", "memo" => "Rent" }
      }

      [["application/x-www-form-urlencoded", params.to_query], ["application/json", params.to_json]].each do |type, input|
        env = Rack::MockRequest.env_for("/", method: "POST", input:, "CONTENT_TYPE" => type)
        request = ActionDispatch::Request.new(Rails.application.env_config.merge(env))

        expect(request.filtered_parameters).to eq(filtered)
      end
    end

    it "leaves similarly named params alone" do
      params = %w[
        account_number_type account_id bank_account_id column_account_number unique_bank_identifier
        legal_entity_id tax_legal_entity_id wise_id wise_recipient_id payment_recipient_id
        payout_method_type login_id error_code category_code recipient_country currency
        amount memo payment_for status pinned
      ].index_with("x")

      expect(filter.filter(params)).to eq(params)
    end
  end
end
