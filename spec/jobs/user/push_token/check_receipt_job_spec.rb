# frozen_string_literal: true

require "rails_helper"

RSpec.describe User::PushToken::CheckReceiptJob do
  let(:push_token) { User::PushToken.create!(user: create(:user), token: "ExponentPushToken[abc123]") }

  def check_with(receipts)
    stub_request(:post, "https://exp.host/--/api/v2/push/getReceipts")
      .with(body: { ids: ["ticket"] }.to_json)
      .to_return(status: 200, body: { data: receipts }.to_json, headers: { "Content-Type" => "application/json" })
    described_class.perform_now(push_token, ticket_id: "ticket")
  end

  it "keeps a device that got the notification, or that has no receipt yet" do
    check_with({ ticket: { status: "ok" } })
    check_with({})

    expect(User::PushToken.exists?(push_token.id)).to be(true)
  end

  it "forgets a device that no longer has the app" do
    check_with({ ticket: { status: "error", details: { error: "DeviceNotRegistered" } } })

    expect(User::PushToken.exists?(push_token.id)).to be(false)
  end

  it "reports other errors and keeps the device" do
    allow(Rails.error).to receive(:unexpected)

    check_with({ ticket: { status: "error", details: { error: "InvalidCredentials" } } })

    expect(Rails.error).to have_received(:unexpected).with(a_string_matching(/push notification/), context: { push_token_id: push_token.id, error: "InvalidCredentials" })
    expect(User::PushToken.exists?(push_token.id)).to be(true)
  end
end
