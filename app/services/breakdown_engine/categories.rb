# frozen_string_literal: true

module BreakdownEngine
  # All of the organization's spending by transaction category, from the same
  # totals as the money flow chart's spending side.
  #
  # Unlike the merchants and users breakdowns, this leaves out card grants' own
  # ledgers: funding a grant is already spending in the Grants category, so
  # counting what the grant was then spent on would count that money twice.
  class Categories
    MIN_SHARE = 0.05

    def initialize(event, start_date: nil, end_date: Time.current)
      @event = event
      @start_date = start_date
      @end_date = end_date
    end

    def run
      cents_by_category = MoneyFlow.new(@event, start_date: @start_date, end_date: @end_date).expenses_by_category
      total_cents = cents_by_category.values.sum

      large, small = cents_by_category.sort_by { |_, cents| -cents }.partition { |_, cents| cents >= total_cents * MIN_SHARE }

      slices = large.map { |label, cents| slice(label, cents) }
      slices << slice("Other", small.sum { |_, cents| cents }) if small.any?
      slices
    end

    private

    def slice(label, cents)
      { name: label, truncated: label, value: cents / 100.0 }
    end

  end
end
