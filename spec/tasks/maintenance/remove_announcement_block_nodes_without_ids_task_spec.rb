# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::RemoveAnnouncementBlockNodesWithoutIdsTask do
  it "removes nested blocks without an ID and keeps blocks with one" do
    kept = { "type" => "Announcement::Block::DonationGoal", "attrs" => { "id" => 1 } }
    missing = { "type" => "Announcement::Block::DonationGoal", "attrs" => { "id" => nil } }
    announcement = Announcement.new(content: {
                                      "type"    => "doc",
                                      "content" => [kept, missing, { "type" => "blockquote", "content" => [{ "type" => "paragraph" }, missing] }]
                                    })
    allow(announcement).to receive(:update_column)

    described_class.process(announcement)

    expect(announcement).to have_received(:update_column).with(:content, {
                                                                 "type"    => "doc",
                                                                 "content" => [kept, { "type" => "blockquote", "content" => [{ "type" => "paragraph" }] }]
                                                               })
  end
end
