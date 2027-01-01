# frozen_string_literal: true

require "rails_helper"

RSpec.describe User::PushToken::DeliverJob do
  let(:user) { create(:user) }
  let(:push_token) { User::PushToken.create!(user:, token: "ExponentPushToken[abc123]") }
  let(:message) { { title: "$12.34 at Bakery", body: "Tap to add your receipt." } }
  let!(:api_token) { create(:api_token, user:) }

  def stub_ticket(ticket)
    stub_request(:post, "https://exp.host/--/api/v2/push/send")
      .to_return(status: 200, body: { data: ticket }.to_json, headers: { "Content-Type" => "application/json" })
  end

  def deliver = described_class.perform_now(push_token, user:, message:)

  it "sends the notification and checks on it later" do
    request = stub_ticket({ status: "ok", id: "ticket" }).with(body: message.merge(to: push_token.token).to_json)

    expect { deliver }.to have_enqueued_job(User::PushToken::CheckReceiptJob).with(push_token, ticket_id: "ticket")
    expect(request).to have_been_requested.once
  end

  it "still sends when the app's API token has expired but can be refreshed" do
    api_token.update!(created_at: 1.day.ago)
    request = stub_ticket({ status: "ok", id: "ticket" })

    deliver

    expect(request).to have_been_requested
  end

  it "sends nothing once the user has signed out or been locked" do
    request = stub_ticket({ status: "ok", id: "ticket" })
    user.revoke_api_access!

    deliver

    expect(request).not_to have_been_requested
  end

  it "sends nothing when the app that registered the device was signed out, even if another app is signed in" do
    request = stub_ticket({ status: "ok", id: "ticket" })
    application = Doorkeeper::Application.create!(name: "App", redirect_uri: "https://example.com", owner: user)
    push_token.update!(application:)

    deliver

    expect(request).not_to have_been_requested
  end

  it "sends nothing when someone else has signed in on the device since" do
    request = stub_ticket({ status: "ok", id: "ticket" })
    other_user = create(:api_token).user
    push_token.update!(user: other_user)

    deliver

    expect(request).not_to have_been_requested
  end

  it "forgets a device that no longer has the app" do
    stub_ticket({ status: "error", message: "not registered", details: { error: "DeviceNotRegistered" } })

    deliver

    expect(User::PushToken.exists?(push_token.id)).to be(false)
  end

  it "retries when Expo is down" do
    stub_request(:post, "https://exp.host/--/api/v2/push/send").to_return(status: 503)

    expect { deliver }.to have_enqueued_job(described_class)
  end
end
