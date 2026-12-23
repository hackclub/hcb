# frozen_string_literal: true

require "rails_helper"

RSpec.describe TaxbanditsService do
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
