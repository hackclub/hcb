# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminMcp::Context do
  subject(:context) { described_class.new(connection:) }

  let(:user) { create(:user, access_level: :admin) }
  let(:connection) { AdminMcp::Connection.generate_for(user:, name: "Test agent").first }

  it "retains user identity and membership but drops staff privileges without saving pretend mode" do
    event = create(:event)
    other_event = create(:event)
    create(:organizer_position, user:, event:)
    connection.update!(pretend_is_not_admin: true)

    expect(context.effective_user).to have_attributes(id: user.id, readonly?: true)
    expect(context.effective_user.events).to contain_exactly(event)
    expect(context.authz.api).to be_nil
    expect(context.allowed_to_read?(event, :show_in_v4?)).to be true
    expect(context.allowed_to_read?(other_event, :show_in_v4?)).to be false
    expect(user.reload).not_to be_pretend_is_not_admin
  end

  it "restricts reads to configured event, grant, and user IDs" do
    event = create(:event)
    other_event = create(:event)
    other_user = create(:user)
    event_grant = build(:card_grant, event:, id: 1)
    scoped_grant = build(:card_grant, event: other_event, id: 2)
    other_grant = build(:card_grant, event: other_event, id: 3)
    transfer = build(:ach_transfer, event:)

    expect(context.record_in_scope?(other_event)).to be true

    connection.update!(scoped_records: { event_ids: [event.id.to_s], card_grant_ids: [scoped_grant.id], user_ids: [user.id] })

    [event, event_grant, scoped_grant, transfer, user].each { |record| expect(context.record_in_scope?(record)).to be true }
    [other_event, other_grant, other_user, Object.new].each { |record| expect(context.record_in_scope?(record)).to be false }
    expect(context.allowed_to_read?(other_event)).to be false
  end
end
