# frozen_string_literal: true

module BreakdownEngine
  class Tags
    def initialize(event, start_date: nil, end_date: Time.current)
      @event = event
      @start_date = start_date
      @end_date = end_date
    end

    def run
      amounts = tagged_items.group("ledger_items_tags.tag_id").sum("ledger_items.amount_cents")

      tags = @event.tags.where(id: amounts.keys).each_with_object([]) do |tag, array|
        amount_cents_sum = amounts[tag.id].abs
        next if amount_cents_sum == 0

        array << {
          name: "#{tag.emoji} #{tag.label}",
          truncated: tag.label,
          value: Money.from_cents(amount_cents_sum).to_f
        }
      end

      # largest first
      tags.sort_by! { |tag| -tag[:value] }

      total_amount = tags.sum { |tag| tag[:value] }
      return [] if total_amount.zero?

      threshold = total_amount * 0.05

      if threshold > 0
        big_tags, small_tags = tags.partition { |tag| tag[:value] >= threshold }

        # ensure at least 10 slices total (9 tags + "Other") if there are enough tags
        min_visible_tags = 9
        if tags.size >= 10 && (big_tags.size + 1) < 10
          needed = min_visible_tags - big_tags.size
          # take largest "small" tags to show individually
          small_tags.sort_by! { |tag| -tag[:value] }
          big_tags.concat(small_tags.shift([needed, small_tags.size].min))
        end

        visible_tags = big_tags
        other_amount = total_amount - visible_tags.sum { |tag| tag[:value] }

        if other_amount > 0 && small_tags.any?
          visible_tags << {
            name: "Other",
            truncated: "Other",
            value: other_amount
          }
        end

        return visible_tags
      end

      tags
    end

    private

    def tagged_items
      ledgers = [@event.ledger, *Ledger.where(card_grant: @event.card_grants)]

      items = Ledger::Query.new({
                                  "$and": [
                                    ({ datetime: { "$gte": @start_date.to_date } } if @start_date.present?),
                                    ({ datetime: { "$lt": @end_date.to_date.next_day } } if @end_date.present?)
                                  ].compact
                                }).execute(ledgers:).unscope(:order)

      items.joins(:ledger_item_tags).where(ledger_items_tags: { tag_id: @event.tags.select(:id) })
    end

  end
end
