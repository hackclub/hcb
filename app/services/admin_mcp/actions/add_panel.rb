# frozen_string_literal: true

module AdminMcp
  module Actions
    class AddPanel < DashboardAction
      FIELDS = %w[title shows sql note position].freeze

      writes :dashboard_panels, :insert,
             about: "Put a panel on a dashboard. `sql` is one SELECT, best written between $$ and $$; HCB runs it again each time your person looks, so use now() rather than dates written out. " \
                    "`shows` is number (one row, up to #{PanelData::MOST_FIGURES} columns), line (a date, then 1 to #{PanelData::MOST_SERIES} number columns), bar (a label or a date, then 1 to #{PanelData::MOST_SERIES} number columns) or table (up to #{PanelData::MOST_ROWS["table"]} rows, linked to their records). " \
                    "Columns named *_cents show as money and *_percent as percentages; other names become labels, so choose readable ones. Leave dates as dates; HCB writes them out. Use `note` to say what's counted and what isn't.",
             example: "INSERT INTO dashboard_panels (dashboard_id, title, shows, sql, note) VALUES (3, 'Waiting for review', 'table', $$SELECT title, amount_cents, waiting_since, url FROM review_queue ORDER BY waiting_since$$, 'Oldest first')",
             required: %w[dashboard_id title shows sql],
             optional: %w[note position],
             approval: APPROVAL

      def check!
        raise Error, "A dashboard holds #{Dashboard::MAX_PANELS} panels. Make another, or take one off." if dashboard && dashboard.panels.count >= Dashboard::MAX_PANELS

        check_panel!
      end

      def run!(_by)
        @panel = dashboard.panels.create!(connection:, title: values["title"], shows: values["shows"], sql: values["sql"], note: values["note"], position: values["position"] || (dashboard.panels.maximum(:position) || 0) + 1)
        { result: done(@panel, note: note_for_agent), changes: { "title" => [nil, @panel.title] } }
      end

      def undo!(_by) = panel&.destroy!

      def sentence = "Add “#{values["title"]}” to the dashboard “#{dashboard_name}”"
      def facts = values.compact_blank.map { |name, value| { label: name == "sql" ? "Query" : name.humanize, value: value.to_s } }

      private

      def dashboard_param = :dashboard_id
      def panel = @panel ||= DashboardPanel.find_by(id: action.result["id"])

      def values
        @values ||= params.slice(*FIELDS).keys.index_with do |name|
          case name
          when "position" then integer(:position, positive: true)
          when "sql" then text(:sql, max: 20_000, required: true)
          when "note" then text(:note, max: 500)
          else text(name, max: 120, required: true)
          end
        end
      end

      # Runs it, so a panel that can't work is the agent's to fix now, not a
      # broken box its person finds later.
      def check_panel!(shows: values["shows"], sql: values["sql"])
        @data = PanelData.new(shows:, sql:, connection:).check!
      end

      def note_for_agent
        return if @data.nil?
        return "It has no rows right now. Make sure that's right, not a filter that never matches." if @data.rows.empty?

        "It only shows the first #{@data.rows.size} rows, and says so." if @data.truncated?
      end

    end
  end
end
