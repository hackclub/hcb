# frozen_string_literal: true

require "rails_helper"

# In a web request these have to give up before Rack::Timeout does, or its
# exception skips the code that handles a failed request.
RSpec.describe "HTTP timeouts" do
  let(:rack_timeout) { 30 }

  it "sets one on every Faraday connection" do
    [Faraday.new(url: "https://example.com"), Faraday.default_connection, ColumnService.conn, Airrecord::Client.new("key").connection].each do |conn|
      expect(conn.options.open_timeout + conn.options.timeout).to be < rack_timeout
    end
  end

  it "lets a Faraday connection set its own, without changing the others" do
    slow = Faraday.new(url: "https://example.com") { |f| f.options.timeout = 60 }

    expect(slow.options.timeout).to eq(60)
    expect(Faraday.new(url: "https://example.com").options.timeout).to eq(20)
  end

  it "sets one on RestClient, which discordrb uses" do
    request = RestClient::Request.new(method: :get, url: "https://discord.com")

    # Net::HTTP retries a GET once after a read timeout
    expect(request.open_timeout + (2 * request.read_timeout)).to be < rack_timeout
    expect(RestClient::Request.new(method: :get, url: "https://discord.com", timeout: 3).read_timeout).to eq(3)
  end

  it "sets one on Google's API clients" do
    options = Google::Apis::AdminDirectoryV1::DirectoryService.new.client_options

    expect(options.open_timeout_sec + options.read_timeout_sec).to be < rack_timeout
    expect(options.send_timeout_sec).to be < rack_timeout
  end

  it "sets one on Twilio, which replaces Faraday's default with its own" do
    expect(TwilioVerificationService::CLIENT.http_client.timeout).to be < rack_timeout
  end
end
