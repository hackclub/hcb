# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminMcp::Connection do
  subject(:connection) { credentials.first }

  let(:user) { create(:user, access_level: :admin) }
  let(:credentials) { described_class.generate_for(user:, name: "Agent") }
  let(:raw_token) { credentials.last }

  describe ".generate_for" do
    it "returns a bearer token and stores only its digest" do
      expect(raw_token).to match(/\Ahcb_amcp_[0-9a-f]{64}\z/)
      expect(connection.reload.token_digest).to eq(Digest::SHA256.hexdigest(raw_token))
      expect(connection.action_permissions).to eq({})
      expect(connection.scoped_records).to eq({})
    end

    it "persists settings and rejects unrecognized permissions" do
      permissions = { "add_internal_comment" => "require_approval" }
      records = { "event_ids" => [1] }
      configured, = described_class.generate_for(user:, name: "Scoped", action_permissions: permissions, scoped_records: records, pretend_is_not_admin: true)

      expect(configured.reload).to have_attributes(action_permissions: permissions, scoped_records: records, pretend_is_not_admin: true)
      expect do
        described_class.generate_for(user:, name: "Invalid", action_permissions: { "internal_note" => "unknown" })
      end.to raise_error(ActiveRecord::RecordInvalid)
    end
  end

  describe ".authenticate" do
    it "finds an active connection from the bearer token" do
      expect(described_class.authenticate(raw_token)).to eq(connection)
    end

    it "rejects blank, malformed, and unknown tokens" do
      [nil, "", connection.token_digest, "hcb_amcp_#{SecureRandom.hex(32)}"].each do |invalid_token|
        expect(described_class.authenticate(invalid_token)).to be_nil
      end
    end

    it "rejects tokens for locked users and revoked connections" do
      user.update!(locked_at: Time.current)
      expect(described_class.authenticate(raw_token)).to be_nil

      user.update!(locked_at: nil)
      connection.disconnect!
      expect(described_class.authenticate(raw_token)).to be_nil
    end
  end

  describe "#disconnect!" do
    it "revokes the connection and cancels only pending batches and their pending items" do
      pending = connection.approval_batches.create!(requested_by_user: user, idempotency_key: "pending", agent_reason: "Test")
      approved = connection.approval_batches.create!(requested_by_user: user, idempotency_key: "approved", agent_reason: "Test", status: :approved)
      item_attributes = { action_name: "internal_note", summary: "Add an internal note" }
      pending_item = pending.items.create!(**item_attributes)
      succeeded_item = pending.items.create!(**item_attributes, position: 1, status: :succeeded)
      other_item = approved.items.create!(**item_attributes)

      connection.disconnect!

      expect(connection.reload.revoked_at).to be_present
      expect(pending.reload).to have_attributes(status: "canceled", decided_at: connection.revoked_at)
      expect(pending_item.reload).to have_attributes(status: "canceled", error_message: "Agent connection disconnected")
      expect(succeeded_item.reload).to be_succeeded
      expect(approved.reload).to be_approved
      expect(other_item.reload).to be_pending
    end
  end

  describe "#effective_pretend_not_admin?" do
    it "uses pretend mode when either the user or the connection enables it" do
      expect(connection).not_to be_effective_pretend_not_admin

      user.update!(pretend_is_not_admin: true)
      expect(connection).to be_effective_pretend_not_admin

      user.update!(pretend_is_not_admin: false)
      connection.update!(pretend_is_not_admin: true)
      expect(connection).to be_effective_pretend_not_admin
    end
  end
end
