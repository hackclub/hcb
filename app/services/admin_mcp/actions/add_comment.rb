# frozen_string_literal: true

module AdminMcp
  module Actions
    class AddComment < Base
      RECORDS = { "transactions" => "Ledger::Item", "organizations" => "Event", "reimbursement_reports" => "Reimbursement::Report" }.freeze

      writes :comments, :insert,
             about: "Comment on a record. record_type is #{RECORDS.keys.join(", ")}. is_staff_only defaults to true.",
             example: "INSERT INTO comments (record_type, record_id, content, is_staff_only) VALUES ('transactions', 123, 'Asked the team for an invoice', true)",
             required: %w[record_type record_id content],
             optional: %w[is_staff_only],
             approval: "needed if anyone would be emailed, which HCB works out. Staff-only comments nobody is emailed about go straight in"

      def authorize!(user) = authz(user).authorize!(draft(user), to: :create?)

      def internal_and_reversible? = staff_only? && emailed.empty?

      def run!(_by)
        # As the agent's person, whoever approves it: it's their comment.
        comment = draft(connection.user).tap(&:save!)
        { changes: { "comment" => [nil, comment.public_id] }, result: { "id" => comment.id } }
      end

      def reversible? = staff_only?
      def undo!(_by) = Comment.find_by(id: action.result["id"])&.destroy!

      def sentence = "Comment on #{subject_name} as #{connection.user.name}"

      def facts
        [
          { label: "Comment", value: content, user_written: true },
          { label: "On", value: subject_name, url: subject_url, user_written: true },
          { label: "Who can see it", value: staff_only? ? "HCB staff only" : "Everyone who can see the record" },
          { label: "Who gets emailed", value: emailed.any? ? emailed.map { |address| address.delete_suffix(">").split(" <").first.delete('"') }.uniq.to_sentence : "Nobody" }
        ]
      end

      def risks = staff_only? ? [] : ["People outside HCB's staff will see it"]

      def organization_ids = [if subject.is_a?(Ledger::Item)
                                Comment.activity_event_for(subject)&.id
                              else
                                (subject.is_a?(Event) ? subject.id : subject.event_id)
                              end]

      def card_grant_id = subject.is_a?(Ledger::Item) ? subject.primary_ledger&.card_grant_id : nil
      def record = subject

      private

      def subject
        @subject ||= begin
          model = RECORDS[params["record_type"]] || raise(Error, "record_type must be one of #{RECORDS.keys.join(", ")}.")
          find(model.constantize, :record_id, params["record_type"].singularize.humanize.downcase, table: params["record_type"]) || raise(Error, "Comment on something once it exists, in another request.")
        end
      end

      def staff_only? = truthy?(:is_staff_only, default: true)
      def content = text(:content, max: 10_000, required: true)
      def draft(user) = Comment.new(commentable: subject, user:, content:, admin_only: staff_only?)

      # Who the comment would email, counting anyone it mentions. The model only
      # counts mentions in saved comments.
      def emailed
        @emailed ||= begin
          comment = draft(connection.user)
          mentioned = comment.mentioned_users
          mentioned = mentioned.select(&:auditor?) if staff_only?
          (subject.comment_recipients_for(comment) + mentioned.excluding(comment.user).map(&:email_address_with_name)).uniq
        end
      end

      def subject_name
        case subject
        when Ledger::Item then "“#{subject.memo}”"
        when Reimbursement::Report then "the report “#{subject.name}”"
        else subject.name
        end
      end

      def subject_url
        case subject
        when Ledger::Item then urls.ledger_item_url(subject)
        when Reimbursement::Report then urls.reimbursement_report_url(subject)
        else urls.event_url(subject)
        end
      end

    end
  end
end
