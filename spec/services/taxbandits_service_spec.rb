# frozen_string_literal: true

require "rails_helper"

RSpec.describe TaxbanditsService do
  describe ".create_from_data" do
    let(:create_url) { "https://api.taxbandits.com/v1.7.3/WhCertificate/Create" }

    before do
      allow(described_class).to receive(:taxbandits_access_token).and_return("token")
      allow(Credentials).to receive(:fetch).and_call_original
      allow(Credentials).to receive(:fetch).with(:TAXBANDITS, :DOMAIN_ID).and_return("hcb.example")
      described_class.instance_variable_set(:@taxbandits_client, nil)
    end

    it "gives up well inside Rack::Timeout's 30s, so the caller sees the timeout" do
      sent_timeout = nil
      allow_any_instance_of(Faraday::Connection).to receive(:run_request).and_wrap_original do |original, *args, &configure|
        original.call(*args) do |req|
          configure.call(req)
          sent_timeout = req.options.timeout
        end
      end
      stub_request(:post, create_url).to_return(status: 200, body: "{}", headers: { "Content-Type" => "application/json" })

      described_class.create_from_data({})

      expect(sent_timeout).to eq(20)
    end

    # Anything but a Faraday::ClientError (a 4xx) is an uncertain outcome to
    # Tax1099ImportService#submit!.
    it "raises a Faraday error other than a rejection when TaxBandits is too slow" do
      stub_request(:post, create_url).to_timeout

      expect { described_class.create_from_data({}) }.to(raise_error { |error|
        expect(error).to be_a(Faraday::Error)
        expect(error).not_to be_a(Faraday::ClientError)
      })
    end
  end

  describe ".taxbandits_access_token" do
    let(:cache) { ActiveSupport::Cache::MemoryStore.new }

    before do
      allow(described_class).to receive(:taxbandits_access_token).and_call_original
      allow(Rails).to receive(:cache).and_return(cache)
      allow(described_class).to receive(:fetch_access_token).and_return("secret-token")
    end

    it "never writes the token to the cache in plaintext" do
      expect(described_class.taxbandits_access_token).to eq("secret-token")

      stored = cache.read(described_class::ACCESS_TOKEN_CACHE_KEY)
      expect(stored).to be_present
      expect(stored).not_to include("secret-token")
      expect(Marshal.dump(cache.instance_variable_get(:@data))).not_to include("secret-token")
    end

    it "reuses the cached token instead of fetching a new one" do
      2.times { described_class.taxbandits_access_token }

      expect(described_class).to have_received(:fetch_access_token).once
    end

    it "fetches a fresh token when the cached entry was tampered with" do
      cache.write(described_class::ACCESS_TOKEN_CACHE_KEY, "garbage--from--redis")
      allow(described_class).to receive(:fetch_access_token).and_return("fresh-token")

      expect(described_class.taxbandits_access_token).to eq("fresh-token")
    end

    [123, true, { "a" => 1 }].each do |value|
      it "fetches a fresh token when the cached entry is a #{value.class} rather than a String" do
        cache.write(described_class::ACCESS_TOKEN_CACHE_KEY, value)
        allow(described_class).to receive(:fetch_access_token).and_return("fresh-token")

        expect(described_class.taxbandits_access_token).to eq("fresh-token")
      end
    end

    it "fetches a fresh token once the encrypted entry itself has expired, even if the cache kept it" do
      stale = described_class.send(:access_token_encryptor).encrypt_and_sign("stale-token", expires_in: 1.minute, purpose: :taxbandits_access_token)
      cache.write(described_class::ACCESS_TOKEN_CACHE_KEY, stale) # no cache TTL
      allow(described_class).to receive(:fetch_access_token).and_return("fresh-token")

      travel(2.minutes) do
        expect(described_class.taxbandits_access_token).to eq("fresh-token")
      end
    end
  end
end
