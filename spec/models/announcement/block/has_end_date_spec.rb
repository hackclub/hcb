# frozen_string_literal: true

require "rails_helper"

RSpec.describe Announcement::Block::HasEndDate do
  let(:announcement) { Announcement.create!(event: create(:event), author: create(:user), title: "Update", content: {}) }

  def top_merchants(parameters)
    Announcement::Block::TopMerchants.new(announcement:, parameters:)
  end

  it "saves a blank end date as the day the block was made, not a moving today" do
    block = top_merchants("start_date" => "", "end_date" => "")
    block.save!

    expect(block.reload.parameters["end_date"]).to eq(Date.current.iso8601)
  end

  it "fills in a blank end date on update too" do
    block = top_merchants("end_date" => "2026-01-20")
    block.save!
    block.update!(parameters: { "start_date" => "", "end_date" => "" })

    expect(block.reload.parameters["end_date"]).to eq(Date.current.iso8601)
  end

  it "keeps a date that's given, zero-padded" do
    block = top_merchants("start_date" => "2026-1-5", "end_date" => "2026-01-20")
    block.save!

    expect(block.reload.parameters).to include("start_date" => "2026-01-05", "end_date" => "2026-01-20")
  end

  it "rejects dates it can't read" do
    %w[garbage 2026-02-31 2026-01-05abc].each do |value|
      expect(top_merchants("start_date" => value, "end_date" => "2026-01-20")).not_to be_valid
      expect(top_merchants("end_date" => value)).not_to be_valid
    end
  end

  it "rejects a start after the end" do
    block = top_merchants("start_date" => "2026-02-01", "end_date" => "2026-01-20")

    expect(block).not_to be_valid
    expect(block.errors.full_messages).to include("Start date must be on or before the end date")
  end

  it "asks for an end date when a future start is left with a blank one (today)" do
    block = top_merchants("start_date" => (Date.current + 5.days).iso8601, "end_date" => "")

    expect(block).not_to be_valid
    expect(block.errors.full_messages).to eq(["Pick an end date: a blank one means today, which is before the start date"])
  end

  it "reads a blank end date saved before they were filled in as today, without changing it" do
    block = top_merchants("end_date" => "2026-01-20")
    block.save!
    block.update_column(:parameters, { "end_date" => "" })

    expect(block.reload.end_date_param.to_date).to eq(Date.current)
    expect(block.parameters["end_date"]).to eq("")
  end
end
