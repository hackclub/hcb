# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::HashDoorkeeperSecretsTask do
  def task_for(model)
    described_class.new.tap { |task| task.model = model }
  end

  def sha256(value) = Doorkeeper::SecretStoring::Sha256Hash.transform_secret(value)

  let_it_be(:user) { create(:user) }
  let(:application) do
    Doorkeeper::Application.create!(name: "Test App", redirect_uri: "https://example.com/callback", owner: user)
  end

  # Look secrets up the way Doorkeeper will once `fallback: :plain` is removed.
  before do
    allow(ApiToken).to receive(:fallback_secret_strategy).and_return(nil)
    allow(Doorkeeper::AccessGrant).to receive(:fallback_secret_strategy).and_return(nil)
    allow(Doorkeeper::Application).to receive(:fallback_secret_strategy).and_return(nil)
  end

  it "only accepts known models" do
    expect(task_for("User")).not_to be_valid
    expect(task_for("ApiToken")).to be_valid
  end

  it "hashes a plaintext ApiToken's token and refresh token" do
    token = create(:api_token, user:, application:, use_refresh_token: true)
    token.update!(token: "hcb_plain-token", refresh_token: "plain-refresh")
    task = task_for("ApiToken")

    expect(task.collection).to include(token)
    task.process(ApiToken.find(token.id))

    expect(ApiToken.by_token("hcb_plain-token")).to eq(token)
    expect(ApiToken.by_refresh_token("plain-refresh")).to eq(token)
  end

  it "hashes a plaintext access grant" do
    grant = Doorkeeper::AccessGrant.create!(application:, resource_owner_id: user.id, redirect_uri: "https://example.com/callback", expires_in: 600, scopes: "read")
    grant.update_column(:token, "plain-grant")
    task = task_for("Doorkeeper::AccessGrant")

    task.collection.each { |record| task.process(record) }

    expect(Doorkeeper::AccessGrant.by_token("plain-grant")).to eq(grant)
  end

  it "hashes plaintext application secrets and skips hashed ones" do
    application.update_column(:secret, "plain-secret")
    hashed = Doorkeeper::Application.create!(name: "Hashed App", redirect_uri: "https://example.com/callback", owner: user)
    hashed_secret = hashed.reload.secret
    task = task_for("Doorkeeper::Application")

    expect(task.collection).to contain_exactly(application)
    task.collection.each { |record| task.process(record) }

    expect(Doorkeeper::Application.by_uid_and_secret(application.uid, "plain-secret")).to eq(application)
    expect(hashed.reload.secret).to eq(hashed_secret)
    expect(task.collection).to be_empty
  end

  it "is a no-op for an already-hashed ApiToken" do
    token = create(:api_token, user:)
    stored = ApiToken.find(token.id).token

    task_for("ApiToken").process(ApiToken.find(token.id))

    expect(ApiToken.find(token.id).token).to eq(stored)
    expect(stored).to eq(sha256(token.plaintext_token))
  end
end
