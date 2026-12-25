# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminMcp::ApprovalItem do
  it "accepts an omitted or earlier dependency and rejects the same or a later position" do
    user = create(:user)
    connection, = AdminMcp::Connection.generate_for(user:, name: "Agent")
    batch = connection.approval_batches.create!(requested_by_user: user, idempotency_key: "batch", agent_reason: "Test")
    attributes = { action_name: "internal_note", summary: "Add an internal note" }
    batch.items.create!(**attributes)
    item = batch.items.build(**attributes, position: 1)

    expect(item).to be_valid
    item.depends_on_position = 0
    expect(item).to be_valid
    item.depends_on_position = 1
    expect(item).not_to be_valid
    item.depends_on_position = 2
    expect(item).not_to be_valid
  end
end
