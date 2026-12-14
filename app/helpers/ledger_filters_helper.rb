# frozen_string_literal: true

module LedgerFiltersHelper
  def ledger_filters_query(changes = {})
    filters = ledger_filters.merge(changes)

    request.query_parameters
           .except(*SetLedgerFilters::FILTER_PARAMS, :page, :commit, :ledger)
           .merge(filters: (filters.to_json if filters.any?))
           .compact
  end

  def ledger_filters_param(**values)
    Ledger::Query::Filters.from_values(values.transform_values { |value| value.respond_to?(:iso8601) ? value.iso8601 : value }).to_json
  end

  def merchant_ledger_link(event, merchant)
    filters = Ledger::Query::Filters.from_values("merchant" => merchant["network_id"])
    return if filters.empty?

    link_to "See all transactions at #{humanized_merchant_name(merchant)}", event_ledger_path(event, filters: filters.to_json)
  rescue Ledger::Query::Error
    nil
  end

  def ledger_filter_form_fields(*filters)
    safe_join(ledger_filters_query(filters.index_with(nil)).map { |key, value| hidden_field_tag(key, value, id: nil) })
  end

  def ledger_filter_link(filter, value, **options, &)
    link_to ledger_filters_query(filter => value),
            class: class_names("flex-auto menu__action", options[:class], "menu__action--active": ledger_filters[filter] == value),
            data: { turbo_prefetch: "false", turbo_frame: ledger_filters_frame }, &
  end

  def ledger_filter_removal(*filters, **options, &)
    link_to ledger_filters_query(filters.index_with(nil)),
            class: options.fetch(:class, "flex items-center"),
            data: { turbo_prefetch: "false", turbo_frame: ledger_filters_frame },
            **options.except(:class), &
  end

end
