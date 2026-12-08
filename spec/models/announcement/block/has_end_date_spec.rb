# frozen_string_literal: true

require "rails_helper"

RSpec.describe Announcement::Block::HasEndDate do
  let(:announcement) { Announcement.create!(event: create(:event), author: create(:user), title: "Update", content: {}) }

  it "saves a blank end date as the day the block was made, not a moving today" do
    block = Announcement::Block::TopMerchants.create!(announcement:, parameters: { "start_date" => "", "end_date" => "" })

    expect(block.reload.parameters["end_date"]).to eq(Date.today.to_s)
  end
end
