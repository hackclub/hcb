# frozen_string_literal: true

module BreakdownEngine
  class Categories
    def initialize(event, start_date: nil, end_date: Time.now)
      @event = event
      @start_date = start_date
      @end_date = end_date
    end

    def run
      amounts = BreakdownEngine.card_charge_items(@event, start_date: @start_date, end_date: @end_date)
                               .group("LOWER(TRIM(SPLIT_PART(card_charges.merchant_category, '*', 1)))")
                               .sum("ledger_items.amount_cents")

      # Charges Stripe gave no category count towards "Other"
      other = { name: "Other", truncated: "Other", value: 0 }

      categories = amounts.each_with_object({}) do |(stripe_category, amount_cents), object|
        value = -amount_cents.to_f / 100

        if stripe_category.blank?
          other[:value] += value
          next
        end

        categorized = BreakdownEngine::Categorizer.new(stripe_category).run

        if object[categorized]
          object[categorized][:value] += value
        else
          object[categorized] = {
            truncated: categorized.truncate(25).strip.titleize,
            name: categorized.titleize,
            value:
          }
        end
      end.values

      categories.select! { |category| category[:value] > 0 }

      total_sum = categories.sum { |category| category[:value] } + [other[:value], 0].max

      filtered_categories = categories.each_with_object([]) do |category, arr|
        if category[:value] / total_sum < 0.05
          other[:value] += category[:value]
        else
          arr << category
        end
      end

      filtered_categories << other if other[:value] > 0
      filtered_categories
    end

  end
end
