# frozen_string_literal: true

require "rails_helper"

RSpec.describe Announcement::BlockPolicy, type: :policy do
  # A published announcement's blocks are only read here.
  authz_equivalence(asks: { "on a published announcement" => %i[show?] }) do |event, user|
    block = ->(author, **attrs) { Announcement::Block::TopMerchants.new(announcement: Announcement.create!(event:, author:, title: "Hi", content: {}, **attrs)) }

    records = {
      "on someone else's announcement" => block.call(create(:user)),
      "on a published announcement"    => block.call(create(:user), aasm_state: "published"),
    }
    records["on the persona's announcement"] = block.call(user) if user
    records
  end
end
