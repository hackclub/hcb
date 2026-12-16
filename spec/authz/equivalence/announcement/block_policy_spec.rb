# frozen_string_literal: true

require "rails_helper"

RSpec.describe Announcement::BlockPolicy, type: :policy do
  authz_equivalence do |event, user|
    block = ->(author) { Announcement::Block::TopMerchants.new(announcement: Announcement.create!(event:, author:, title: "Hi", content: {})) }

    records = { "on someone else's announcement" => block.call(create(:user)) }
    records["on the persona's announcement"] = block.call(user) if user
    records
  end
end
