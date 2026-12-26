# frozen_string_literal: true

module AdminMcp
  # The writes HCB understands. An agent writes INSERT, UPDATE or DELETE; Writer
  # matches it to one of these. The SQL itself is never run.
  #
  # Anything not listed can't be done, and gets a message saying so.
  module Actions
    ALL = %w[
      TagTransaction UntagTransaction RenameTransaction LabelOrganization UnlabelOrganization SetRiskLevel
      AddComment CreateTransfer ApproveTransfer RejectTransfer RejectAch RejectCheck
      CreateOrganization FreezeOrganization InviteMember FreezeCard ShareSensitive CancelRequest GiveFeedback
      CreateDashboard ChangeDashboard DeleteDashboard AddPanel ChangePanel DeletePanel
    ].freeze

    # Writes nobody's agent may ask for, whatever a person would approve (A15).
    NEVER = {
      "users"           => "Agents can't change someone's account, sign-in or access level, even with approval. A person does that in HCB.",
      "app_connections" => "Agents can't change what's signed in to HCB. A person does that in their settings.",
      "history"         => "History can't be changed.",
    }.freeze

    module_function

    def list = ALL.map { |name| const_get(name) }
    def fetch(kind) = list.find { |action| action.kind == kind } || raise(Error, "HCB no longer supports #{kind}.")

    def for(operation, table) = list.select { |action| action.table == table && action.operation == operation }

    # How to write to `table`, for `describe`.
    def writes_to(table, connection)
      list.select { |action| action.table == table }.map do |action|
        rule = connection.rule_for(action.kind)
        { action: action.kind, sql: action.example, does: action.about, approval: if rule == "blocked"
                                                                                    "blocked by your person"
                                                                                  else
                                                                                    (rule == "approval" ? "always, your person chose that" : action.approval_note)
                                                                                  end
}
      end
    end
  end
end
