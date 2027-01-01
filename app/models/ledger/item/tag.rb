# frozen_string_literal: true

# == Schema Information
#
# Table name: ledger_items_tags
#
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#  ledger_item_id :bigint           not null, primary key
#  tag_id         :bigint           not null, primary key
#
# Indexes
#
#  index_ledger_items_tags_on_tag_id  (tag_id)
#
# Foreign Keys
#
#  fk_rails_...  (ledger_item_id => ledger_items.id)
#  fk_rails_...  (tag_id => tags.id)
#
class Ledger
  class Item < ApplicationRecord
    class Tag < ApplicationRecord
      self.table_name = "ledger_items_tags"
      self.primary_key = [:ledger_item_id, :tag_id]

      belongs_to :ledger_item, class_name: "Ledger::Item"
      # `::Tag` is required: inside the `Ledger::Item` namespace, `:tag` would
      # otherwise resolve to this class (Ledger::Item::Tag), making `tags`
      # associations self-referential and producing invalid SQL.
      belongs_to :tag, class_name: "::Tag"
      has_one :event, through: :tag

      # Tags are on the ledger row but not in ledger_items, so the item's own
      # broadcast doesn't cover them. Tag deletion and Ledger::Item#prune_tags_outside_event!
      # use delete_all, which skips this.
      after_commit { ledger_item.broadcast_to_ledgers }

    end

  end

end
