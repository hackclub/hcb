# frozen_string_literal: true

require "rails_helper"

RSpec.describe Announcement::Block::DonationSummary do
  let(:announcement) { Announcement.create!(event: create(:event), author: create(:user), title: "Update", content: {}) }

  it "saves a blank start date as a month before the block was made, not a moving one" do
    block = described_class.create!(announcement:, parameters: { "start_date" => "", "end_date" => "" })

    expect(block.reload.parameters).to include("start_date" => 1.month.ago.to_date.iso8601, "end_date" => Date.current.iso8601)
  end
end
