# frozen_string_literal: true

module AdminMcp
  module Actions
    # R7: asks the agent's person to share one hidden cell.
    class ShareSensitive < Base
      writes :sensitive_access, :insert,
             about: "Ask to see one hidden value. Once your person agrees, run your query again within an hour and the value is there.",
             example: "INSERT INTO sensitive_access (table_name, record_id, column_name) VALUES ('users', 123, 'birthday')",
             required: %w[table_name record_id column_name]

      def authorize!(user)
        raise Authz::Forbidden unless Cells.shareable?(access, subject, column) && user.id == connection.user_id
      end

      def owner_only? = true

      def check!
        raise Error, "#{params["table_name"]}.#{params["column_name"]} isn't hidden, so just query it." unless column.sensitive?
        raise Error, "You can't see #{table.name} #{record_id}." if Reader.new(access).visible_ids(table.name, [record_id]).empty?
        raise Error, "There's nothing there to share: it's empty." if Cells.value(table.name, column, subject).blank?
      end

      def run!(_by)
        disclosure = AdminMcp::Disclosure.create!(connection:, action:, table_name: table.name, column_name: column.name, record_id:, expires_at: AdminMcp::Disclosure::TTL.from_now)
        { result: { "readable_until" => disclosure.expires_at.iso8601, "how" => "Query #{table.name}.#{column.name} for id #{record_id} again" } }
      end

      def sentence = "Show your agent the #{column.name.humanize.downcase} of #{subject_name}"
      def facts = [{ label: "What", value: column.name.humanize, detail: column.note }, { label: "Whose", value: subject_name, user_written: true }, { label: "Who gets it", value: connection.name, detail: "Only this agent, for an hour. It goes to whichever company runs the agent's AI" }]
      def risks = ["Once your agent has read it, HCB can't take it back"]
      def organization_ids = []
      def record = subject.persisted? ? subject : nil

      private

      def table = @table ||= Catalog.new(access).fetch(params["table_name"].to_s)
      def record_id = integer(:record_id)
      def column = @column ||= table.columns_for(access).find { |c| c.name == params["column_name"] } || raise(Error, table.withheld.include?(params["column_name"]) ? "#{params["column_name"]} is a credential. It's never shared, even with approval." : "#{table.name} has no column #{params["column_name"]}.")

      def subject
        raise Error, "#{table.name}.#{column.name} isn't hidden, so just query it." unless column.sensitive?

        @subject ||= column.model.unscoped.find_by(id: record_id) || raise(Error, "There's no row #{record_id} in #{table.name}.")
      end

      def subject_name = subject.try(:name) || subject.try(:recipient_name) || "#{table.name.singularize.humanize.downcase} #{record_id}"

    end
  end
end
