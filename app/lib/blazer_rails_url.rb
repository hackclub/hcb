# frozen_string_literal: true

# Turns Blazer result cells into links to the record they name.
#
# Any column whose name starts with `rails_url_for_` is read as a
# `Model;ID` reference (for example `Ledger::Item;182703`) and rendered as a
# link to that record's page, as built by Rails' `polymorphic_path`. Because it
# goes through the record's `to_param`, models using hashids (`/transactions/0ofopdA`)
# or slugs (`/hackhv`) get the same URL the rest of the app uses.
#
#   SELECT concat('Ledger::Item;', li.id) AS rails_url_for_ledger_item FROM ledger_items li
#
# Cells that aren't a `Model;ID` reference, name an unknown model, name a
# missing record, or name a record with no route are shown unchanged.
module BlazerRailsUrl
  COLUMN_PREFIX = "rails_url_for_"
  REFERENCE = /\A(?<model>[A-Z][A-Za-z0-9]*(?:::[A-Z][A-Za-z0-9]*)*);(?<id>\d+)\z/

  def self.column?(name)
    name.to_s.start_with?(COLUMN_PREFIX)
  end

  # Returns `{ "Model;ID" => path }` for every value that resolves to a
  # routable record. Records are loaded with one query per model, so a column
  # of thousands of rows doesn't issue thousands of queries.
  def self.paths_for(values)
    references = values.filter_map { |value| parse(value) }.uniq

    references.group_by { |reference| reference[:model] }.each_with_object({}) do |(model, refs), paths|
      records = model.where(id: refs.map { |ref| ref[:id] }).index_by(&:id)

      refs.each do |ref|
        record = records[ref[:id]]
        next if record.nil?

        path = path_for(record)
        paths[ref[:value]] = path if path
      end
    end
  end

  def self.parse(value)
    return unless value.is_a?(String)

    match = REFERENCE.match(value)
    return unless match

    model = match[:model].safe_constantize
    return unless model.is_a?(Class) && model < ApplicationRecord && !model.abstract_class?

    { value:, model:, id: match[:id].to_i }
  end
  private_class_method :parse

  def self.path_for(record)
    Rails.application.routes.url_helpers.polymorphic_path(record)
  rescue NoMethodError, ActionController::UrlGenerationError
    # The model has no `show` route (or its route needs more than the record).
    nil
  end
  private_class_method :path_for

  # Prepended onto Blazer::BaseHelper in config/initializers/blazer.rb.
  module Helper
    def blazer_format_value(key, value)
      path = blazer_rails_url_paths[value] if BlazerRailsUrl.column?(key)

      if path
        link_to value, path, target: "_blank", rel: "noopener"
      else
        super
      end
    end

    private

    # Resolves every `rails_url_for_` cell in the results at once, the first
    # time one is rendered.
    def blazer_rails_url_paths
      @blazer_rails_url_paths ||= begin
        columns = Array(@columns)
        indexes = columns.each_index.select { |i| BlazerRailsUrl.column?(columns[i]) }
        values = indexes.empty? ? [] : Array(@rows).flat_map { |row| row.values_at(*indexes) }

        BlazerRailsUrl.paths_for(values)
      end
    end
  end
end
