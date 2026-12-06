# frozen_string_literal: true

# Builds ledger items for metric specs. A ledger item normally works out its
# amount, author, status and date from its transactions and linked object when
# it's mapped, so set them directly once it's on the ledger.
module MetricLedgerSupport
  def create_ledger_item(ledger:, amount_cents:, type: nil, author: nil, status: "settled", datetime: Time.utc(Metric.year, 6, 1), special_appearance: nil, memo: "Test ledger item")
    item = create(:ledger_item)
    Ledger::Mapping.create!(ledger:, ledger_item: item, on_primary_ledger: true)
    item.update_columns(amount_cents:, linked_object_type: type, author_id: author&.id, status:, datetime:, special_appearance:, memo:)
    item
  end
end

RSpec.configure do |config|
  config.include MetricLedgerSupport, type: :model
end
