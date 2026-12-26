# frozen_string_literal: true

module AdminMcpDashboardsHelper
  # "raised_cents" reads as "Raised".
  def panel_label(column) = column.sub(/_(cents|percent)\z/, "").humanize

  # Tables get the full width. Others go two to a row, unless one would be left
  # with a gap beside it.
  def wide_panels(panels)
    panels.chunk_while { |a, b| !a.shows_table? && !b.shows_table? }.flat_map do |run|
      run.first.shows_table? ? run : run.drop(run.size - (run.size % 2))
    end
  end

  # A value from a panel's query, as people write it. The column's name says
  # what kind it is, as it does everywhere else agents look.
  def panel_value(column, value)
    case value
    when nil then "–"
    when true then "Yes"
    when false then "No"
    when Numeric
      if column.end_with?("_cents") then render_money(value)
      elsif column.end_with?("_percent") then "#{number_with_delimiter(value.round(1))}%"
      elsif column.match?(/(\A|_)(id|year)\z/) then value.to_s
      else number_with_delimiter(value.is_a?(Float) ? value.round(2) : value)
      end
    when Array then value.map { |item| panel_value(column, item) }.join(", ")
    when Hash then value.map { |key, item| "#{key}: #{panel_value(key, item)}" }.join(", ")
    else
      text = value.to_s
      text.match?(AdminMcp::PanelData::TIME) ? panel_time(text) : text.gsub(AdminMcp::Cells::MARKER, "Hidden")
    end
  end

  # date_trunc and dates come back as midnight, where the time means nothing.
  def panel_time(text)
    time = Time.zone.parse(text).utc
    midnight = time == time.beginning_of_day
    time.strftime(midnight ? "%b %-d, %Y" : "%b %-d, %Y %-l:%M %p UTC")
  end

  # Only pages in HCB. Text people typed can end up in any column, so a link to
  # anywhere else stays as text.
  def panel_link(value)
    value if value.is_a?(String) && value.start_with?("#{AdminMcp::Catalog.base_url}/")
  end

  # Rows with their own link in `url` get it on the first column instead.
  def panel_table(data)
    link = data.columns.index("url")
    shown = data.columns.each_index.reject { |index| index == link }
    rows = data.rows.map do |row|
      shown.map.with_index do |index, place|
        href = place.zero? && link ? panel_link(row[link]) : panel_link(row[index])
        text = panel_link(row[index]) ? "Open" : panel_value(data.columns[index], row[index])
        { text:, href:, number: row[index].is_a?(Numeric), long: text.length > 40 }
      end
    end
    { headings: shown.map { |index| panel_label(data.columns[index]) }, rows: }
  end

  def panel_chart(data)
    {
      kind: data.shows, overTime: data.over_time?, money: data.money?,
      series: data.series.map { |name| panel_label(name) },
      points: data.rows.map do |row|
        {
          label: panel_value(data.columns.first, row.first).truncate(80),
          at: (Time.zone.parse(row.first).to_i * 1000 if data.over_time?),
          values: row.drop(1).map { |value| value && data.money? ? value / 100.0 : value },
          shown: row.drop(1).map.with_index { |value, index| panel_value(data.series[index], value) },
        }
      end,
    }
  end
end
