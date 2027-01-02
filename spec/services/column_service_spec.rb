# frozen_string_literal: true

require "rails_helper"

RSpec.describe ColumnService do
  describe ".get / .post path validation" do
    [
      "/institutions/../../entities/ABCDDE11",
      "/transfers/international-wire/../../bank-accounts?/tracking",
      "/transfers/checks/..%2F..%2Fbank-accounts",
      "/transfers/checks/a b",
      "/transfers/checks/x#frag",
      "//evil.example.com/x",
      "/institutions/",
      "institutions/DEUTDEDB",
      "",
    ].each do |path|
      it "rejects #{path.inspect} without sending a request" do
        expect(described_class).not_to receive(:conn)

        expect { described_class.get(path) }.to raise_error(ArgumentError, /invalid Column path/)
        expect { described_class.post(path, idempotency_key: "key") }.to raise_error(ArgumentError, /invalid Column path/)
      end
    end

    it "allows plain id segments" do
      response = double(body: { "ok" => true })
      conn = double
      allow(described_class).to receive(:conn).and_return(conn)

      expect(conn).to receive(:get).with("/transfers/checks/chkt_2abcDEF123", {}).and_return(response)
      expect(described_class.get("/transfers/checks/chkt_2abcDEF123")).to eq("ok" => true)

      expect(conn).to receive(:get).with("/bank-accounts/bacc_123/account-numbers", { limit: 1 }).and_return(response)
      described_class.get("/bank-accounts/bacc_123/account-numbers", limit: 1)
    end
  end

  describe ".post error reporting" do
    it "keeps bank account details out of AppSignal custom data" do
      stub_request(:post, "https://api.column.com/transfers/ach")
        .to_return(status: 400, body: { counterparty: { account_number: "123456789" } }.to_json, headers: { "Content-Type" => "application/json" })
      allow(Appsignal).to receive(:add_tags)
      allow(Appsignal).to receive(:add_custom_data)

      expect {
        described_class.post("/transfers/ach", idempotency_key: "key", amount: 100, account_number_id: "acno_1",
                                               counterparty: { account_number: "123456789", routing_number: "021000021" })
      }.to raise_error(Faraday::BadRequestError)

      expect(Appsignal).to have_received(:add_custom_data) do |data|
        expect(data[:column][:params]).to include(amount: 100, account_number_id: "acno_1",
                                                  counterparty: { account_number: "[FILTERED]", routing_number: "[FILTERED]" })
        expect(data[:column][:response_body]).to eq("counterparty" => { "account_number" => "[FILTERED]" })
      end
    end
  end

  describe ".error_to_admin_message" do
    it "shows Column's message and details" do
      error = Faraday::BadRequestError.new(nil, { status: 400, body: { "message" => "Invalid transfer", "details" => { "amount" => "too large" } } })

      expect(described_class.error_to_admin_message(error)).to eq("Invalid transfer amount: too large")
    end

    it "says the outcome is unknown when Column never answered" do
      [Faraday::TimeoutError.new("Net::ReadTimeout"), Faraday::ConnectionFailed.new("Connection reset by peer")].each do |error|
        expect(described_class.error_to_admin_message(error)).to start_with("Column didn't respond.")
      end
    end
  end

  describe ".filter_for_report" do
    it "filters bank details in arrays and drops bodies it can't filter" do
      expect(described_class.filter_for_report([{ "account_number" => "123456789" }])).to eq([{ "account_number" => "[FILTERED]" }])
      expect(described_class.filter_for_report("account 123456789")).to eq("[OMITTED]")
      expect(described_class.filter_for_report(nil)).to be_nil
    end
  end
end
