# frozen_string_literal: true

require "rails_helper"

RSpec.describe Metric::User::MostInteractedWith do
  let(:event) { create(:event) }
  let(:user) { create(:user) }
  let(:friend) { create(:user) }
  let(:acquaintance) { create(:user) }

  # A comment makes its ledger item recount itself from its linked object,
  # which these items don't have. Keep the author set on them by hand.
  before { allow_any_instance_of(Ledger::Item).to receive(:refresh!) }

  def transaction_by(author)
    item = create_ledger_item(ledger: event.ledger, amount_cents: -1_000, type: "CardCharge", author:)
    create(:hcb_code, ledger_item_id: item.id)
  end

  def comment(on:, by:)
    create(:comment, commentable: on, user: by).tap { |c| c.update_columns(created_at: Time.utc(Metric.year, 6, 1)) }
  end

  it "finds who this user commented back and forth with the most" do
    mine = transaction_by(user)
    comment(on: mine, by: friend)
    comment(on: mine, by: acquaintance)
    comment(on: transaction_by(friend), by: user)

    expect(described_class.new(subject: user).calculate).to include(id: friend.id, comments: 2)
  end

  it "ignores comments on this user's own transactions by themself" do
    mine = transaction_by(user)
    comment(on: mine, by: user)

    expect(described_class.new(subject: user).calculate).to be_nil
  end
end
