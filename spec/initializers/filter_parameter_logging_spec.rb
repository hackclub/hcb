# frozen_string_literal: true

require "rails_helper"

RSpec.describe "filter_parameters" do
  def request_for(path)
    ActionDispatch::Request.new(Rails.application.env_config.merge(Rack::MockRequest.env_for(path)))
  end

  let(:secret) { "eyJfcmFpbHMiOnt9fQ==--abc123" }
  let(:upload_url) { "https://hcb.hackclub.com/hcb/abc/attach_receipt?s=#{CGI.escape(secret)}" }
  let(:filtered_upload_url) { "https://hcb.hackclub.com/hcb/abc/attach_receipt?s=[FILTERED]" }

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
end
