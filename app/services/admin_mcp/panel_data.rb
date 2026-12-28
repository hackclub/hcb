# frozen_string_literal: true

module AdminMcp
  # Runs a dashboard panel's SELECT and checks the answer suits how it's shown.
  #
  # It goes through Reader like any other query, so the same tables, row rules
  # and current role apply each time. The one difference: hidden values always
  # stay hidden. A person agrees to share one with an agent for an hour, not to
  # have it on a page that stays open.
  class PanelData
    MOST_ROWS = { "number" => 1, "line" => 400, "bar" => 30, "table" => 100 }.freeze
    MOST_FIGURES = 4
    MOST_SERIES = 3
    TIME = /\A\d{4}-\d{2}-\d{2}(T[\d:.]+(Z|[+-]\d{2}:\d{2}))?\z/

    attr_reader :shows

    def initialize(shows:, sql:, connection:)
      @shows = shows
      @sql = sql
      @access = Access.new(connection.without_disclosures)
    end

    # Raises an Error an agent can act on.
    def check!
      raise Error, "shows must be one of #{MOST_ROWS.keys.join(", ")}." unless MOST_ROWS.key?(shows)

      result
      case shows
      when "number" then check_number!
      when "line", "bar" then check_chart!
      end
      self
    end

    delegate :rows, to: :result
    delegate :columns, to: :result
    def truncated? = result.truncated && shows != "number"
    delegate :filtered?, to: :@access
    delegate :mode, to: :@access

    # For charts: whether they run along time, which spaces them by date.
    def over_time? = rows.any? && rows.all? { |row| row.first.to_s.match?(TIME) }
    def series = columns.drop(1)
    def money? = series.any? && series.all? { |name| name.end_with?("_cents") }

    private

    def result
      @result ||= begin
        statements = Sql.parse(@sql)
        raise Error, "A panel's sql is one SELECT." unless statements.one? && statements.first.node == :select_stmt

        Reader.new(@access).select(statements.first, limit: MOST_ROWS.fetch(shows), links: shows == "table" && !links_itself?(statements.first.select_stmt))
      end
    end

    # A query that picks its own `url` needs no more links beside it.
    def links_itself?(select)
      select.target_list.any? do |target|
        name = target.res_target.name.presence || target.res_target.val.then { |value| value.column_ref.fields.last.string&.sval if value&.node == :column_ref }
        name == "url"
      end
    end

    def check_number!
      raise Error, "A number panel's SELECT returns one row. Add an aggregate, or use shows = 'table'." if result.truncated
      raise Error, "A number panel shows up to #{MOST_FIGURES} columns, one figure each." if columns.size > MOST_FIGURES
    end

    def check_chart!
      raise Error, "A #{shows} panel's SELECT returns a label#{" (a date)" if shows == "line"}, then 1 to #{MOST_SERIES} number columns." unless series.size.between?(1, MOST_SERIES)

      wrong = series.each_with_index.find { |_, index| rows.any? { |row| !row[index + 1].nil? && !row[index + 1].is_a?(Numeric) } }
      raise Error, "#{wrong.first} isn't a number, so a #{shows} panel can't draw it." if wrong
      raise Error, "Money (*_cents) and other numbers need different scales, so put them in separate panels." if !money? && series.any? { |name| name.end_with?("_cents") }
      raise Error, "A line panel's first column is a date or time. For anything else use shows = 'bar'." if shows == "line" && rows.any? && !over_time?
    end

  end
end
