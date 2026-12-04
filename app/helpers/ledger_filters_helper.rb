# frozen_string_literal: true

module LedgerFiltersHelper
  def ledger_filter_clause(filter, value)
    case filter.to_s
    when "tag" then { tag: { "$eq": value.id } }
    when "user" then { author: { "$eq": value.slug } }
    when "type" then { linked_object_type: SetLedgerFilters::TYPE_PREDICATES[value] }
    when "direction" then { amount_cents: { (value == "revenue" ? "$gt" : "$lt") => 0 } }
    when "category" then { category: { "$eq": value.slug } }
    when "merchant" then { merchant: { "$eq": value } }
    when "start" then { datetime: { "$gte": value.to_date.iso8601 } }
    when "end" then { datetime: { "$lt": value.to_date.next_day.iso8601 } }
    when "missing_receipts"
      {
        "$and": [
          { receipt_count: { "$eq": 0 } },
          { receipt_required: { "$eq": true } },
          { marked_no_or_lost_receipt_at: { "$eq": nil } }
        ]
      }
    end.deep_stringify_keys
  end

  def ledger_filters_param(**values)
    Base64.urlsafe_encode64(ledger_filter_clauses(**values).to_json, padding: false)
  end

  def ledger_filter_clauses(**values)
    values.compact.to_h { |filter, value| [filter, ledger_filter_clause(filter, value)] }
  end

  def ledger_filter_option(filter, value, **options, &)
    button_tag type: "button",
               class: class_names("flex-auto menu__action", options[:class], "menu__action--active": ledger_filter_applied?(filter, value)),
               data: { action: "ledger-filters#apply", ledger_filters_changes_param: ledger_filter_clauses(filter => value).to_json },
               **options.except(:class), &
  end

  def ledger_filter_removal(*filters, **options, &)
    button_tag type: "button",
               data: { action: "ledger-filters#apply", ledger_filters_changes_param: filters.index_with(nil).to_json },
               **options, &
  end

end
