# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillMissingReceiptsLedgersTask do
  include_context "card locking charges"

  let(:now) { Time.zone.parse("2026-10-10 12:00:00") }

  before { travel_to(now) }

  # A user from before the ledger existed: no ledger, so the charges made in
  # the meantime were never mapped.
  def user_without_ledger
    create(:user).tap { |user| user.update_column(:missing_receipts_ledger_id, nil) }
  end

  it "collects the users still without a ledger" do
    legacy = user_without_ledger
    current = create(:user)

    expect(described_class.new.collection).to include(legacy)
    expect(described_class.new.collection).not_to include(current)
  end

  it "opens the user's ledger and maps the charges that still need a receipt onto it" do
    user = user_without_ledger
    missing = create_settled_card_charge(user:, settled_at: 1.day.ago)
    uploaded = create_settled_card_charge(user:, settled_at: 2.days.ago, uploaded_at: 1.day.ago)
    marked = create_settled_card_charge(user:, settled_at: 2.days.ago)
    marked.no_or_lost_receipt!
    someone_elses = create_settled_card_charge(user: create(:user), settled_at: 1.day.ago)

    described_class.new.process(user)

    ledger = user.reload.missing_receipts_ledger
    expect(ledger).not_to be_primary
    expect(ledger.items).to contain_exactly(missing)
    expect(ledger.items).not_to include(uploaded, marked, someone_elses)
    expect(described_class.new.collection).not_to include(user)
  end

  it "leaves a user with no charges with an empty ledger" do
    user = user_without_ledger

    described_class.new.process(user)

    expect(user.reload.missing_receipts_ledger.items).to be_empty
  end
end
