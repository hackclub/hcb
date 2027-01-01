# frozen_string_literal: true

require "rails_helper"

# Needs real transactions on two connections, so this cleans up after itself.
RSpec.describe ApiEvent do
  self.use_transactional_tests = false

  after { described_class.where(resource_public_id: "tag_horizon").delete_all }

  def write!
    described_class.create!(event_type: "tag.created", resource_type: "tag", resource_public_id: "tag_horizon", subject_type: "Tag", subject_id: 1, user_id: nil, audience: "readers")
  end

  it "keeps back what was written while an older transaction is still open" do
    opened = Queue.new
    finish = Queue.new
    slow = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        described_class.transaction do
          write!
          opened << true
          finish.pop
        end
      end
    end
    opened.pop
    quick = write!

    settled = -> { described_class.settled.where(resource_public_id: "tag_horizon") }
    expect(settled.call).to be_empty

    finish << true
    slow.join
    expect(settled.call.order(:xact_id, :id).last).to eq(quick)
    expect(settled.call.count).to eq(2)
  end
end
