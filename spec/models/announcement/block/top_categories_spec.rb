# frozen_string_literal: true

require "rails_helper"

RSpec.describe Announcement::Block::TopCategories do
  def block_for(event)
    item = create(:ledger_item)
    Ledger::Mapping.create!(ledger: event.ledger, ledger_item: item, on_primary_ledger: true)
    create(:canonical_transaction, ledger_item: item, category_slug: "rent")
    item.update_columns(amount_cents: -100_00, datetime: Time.current, linked_object_type: "AchTransfer", ct_count: 1)

    announcement = Announcement.create!(event:, author: create(:user), title: "Update", content: {})
    described_class.create!(announcement:, parameters: { start_date: 1.month.ago.to_date, end_date: Date.current })
  end

  it "breaks spending down by transaction category" do
    expect(block_for(create(:event)).render_html(is_email: true)).to include("<strong>Rent</strong>: $100.00")
  end

  it "is empty for organizations that hide their income and expenses" do
    [Event::Plan::HackClubHQ, Event::Plan::HackClubAffiliate].each do |plan_type|
      block = block_for(create(:event, plan_type:))

      expect(block).to be_empty
      expect(block.render_html(is_email: true)).not_to include("$100.00")
    end
  end
end
