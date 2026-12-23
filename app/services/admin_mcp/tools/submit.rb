# frozen_string_literal: true

module AdminMcp
  module Tools
    class Submit < Base
      tool_name "submit"
      title "Ask HCB to change something"
      description <<~TEXT.squish
        Takes INSERT, UPDATE and DELETE statements on HCB's tables (`describe` a table for the writes it takes) and turns
        every row into one action. Actions inside HCB that can be undone run straight away. Anything else makes one request
        for a person to approve in HCB, and nothing in it runs until they do. Separate statements with semicolons; they run in
        order, and one failing doesn't stop the others. Wrap them in BEGIN and COMMIT if they only make sense together.
        To use a row an earlier statement makes: INSERT ... RETURNING id AS new_org, then ref('new_org').
      TEXT
      input_schema(
        properties: {
          sql: { type: "string", description: "The statements." },
          reason: { type: "string", description: "Why, for the person approving. They see it marked as your words, next to HCB's own facts." },
          goal: GOAL,
          idempotency_key: { type: "string", description: "Any unique text. If a call times out, send the same key again and nothing happens twice." },
          repeat: { type: "boolean", description: "Send it even though the same request was made in the last day." },
        },
        required: %w[sql reason goal]
      )
      annotations(read_only_hint: false, destructive_hint: false, idempotent_hint: true, open_world_hint: false, title: "Ask HCB to change something")

      class << self
        private

        def perform(connection, log, sql:, reason:, idempotency_key: nil, repeat: false)
          result = Writer.new(connection).submit(sql:, reason:, idempotency_key:, repeat:)
          submission = result.submission
          Runner.new(submission).run! if !result.existing && submission.actions.none?(&:needs_approval?)
          submission.reload
          log.merge!(row_count: submission.actions.size, tables: submission.actions.map { |action| action.handler.class.table }.uniq)

          {
            request_id: submission.id, status: submission.status, url: submission.url,
            what_now: what_now(submission, result.existing),
            actions: submission.actions.map { |action| describe(action) },
          }
        end

        def what_now(submission, existing)
          said = case submission.status
                 when "waiting" then "Nothing has happened yet. Give your person the url so they can approve or reject it in HCB. Check later with SELECT * FROM request_actions WHERE request_id = #{submission.id}."
                 when "rejected" then "#{submission.decided_by&.name} rejected this#{": #{submission.decision_note}" if submission.decision_note}. Don't send it again unless something has changed."
                 when "finished" then submission.actions.all?(&:done?) ? "Done." : "Some of it didn't work. See each action."
                 else "It's #{submission.status}."
                 end
          existing ? "You already asked for exactly this, so nothing new was sent. #{said} To really do it again, pass repeat: true." : said
        end

        def describe(action)
          { position: action.position, action: action.kind, says: action.handler.sentence, status: action.status, needs_approval: action.needs_approval?, waits_for: action.depends_on.presence, error: action.error, result: action.result.presence }.compact
        end

      end

    end
  end
end
