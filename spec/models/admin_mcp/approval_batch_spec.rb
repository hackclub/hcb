# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminMcp::ApprovalBatch do
  it "requires the connection owner to decide or be recorded as approving sensitive sharing" do
    owner = create(:user, :make_admin)
    connection, = AdminMcp::Connection.generate_for(user: owner, name: "Agent")
    batch = connection.approval_batches.create!(
      kind: :sensitive_data, requested_by_user: owner, idempotency_key: "profile", agent_reason: "Review"
    )
    batch.items.create!(
      action_name: "request_sensitive_data_access", target_type: "User", target_id: owner.id,
      position: 0, summary: "Read email", parameters: { record_type: "user", fields: ["email"] }
    )

    [create(:user, :make_admin), create(:user)].each do |reviewer|
      expect(AdminMcp::ActionBatch.can_review?(batch, reviewer)).to be(false)
      expect { AdminMcp::ActionBatch.approve!(batch, user: reviewer) }.to raise_error(Authz::Forbidden)
      expect { AdminMcp::ActionBatch.reject!(batch, user: reviewer, reason: "No") }.to raise_error(Authz::Forbidden)
      expect(batch.reload).to be_pending
      batch.assign_attributes(status: :approved, approved_by_user: reviewer)
      expect(batch).not_to be_valid
      batch.reload
    end

    AdminMcp::ActionBatch.approve!(batch, user: owner)
    expect(batch.reload).to be_approved
  end
end
