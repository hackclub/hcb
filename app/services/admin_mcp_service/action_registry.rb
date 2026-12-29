# frozen_string_literal: true

module AdminMcpService
  # Authoritative registry of actions that can be requested through `run`.
  #
  # A2: HCB decides which actions are internal & reversible — NEVER the agent.
  # A15: Account takeover / impersonation / auth-bypass actions are strictly prohibited.
  module ActionRegistry
    ActionDef = Data.define(
      :name,
      :category,
      :internal_and_reversible,
      :prohibited,
      :description,
      :required_params,
      :optional_params,
      :undoable
    ) do
      def default_policy
        return "block" if prohibited
        return "allow" if internal_and_reversible

        "require_approval"
      end

      def prohibited? = prohibited
      def internal_and_reversible? = internal_and_reversible
    end

    ACTIONS = {
      # === Internal & Reversible (A2: no approval by default; 1-click Undo per A16) ===
      "add_event_tag"          => ActionDef.new(
        name: "add_event_tag",
        category: "organization_tagging",
        internal_and_reversible: true,
        prohibited: false,
        description: "Attach an internal admin EventTag to an organization (no notifications, 1-click undoable).",
        required_params: %w[event_id tag_name],
        optional_params: %w[purpose],
        undoable: true
      ),
      "remove_event_tag"       => ActionDef.new(
        name: "remove_event_tag",
        category: "organization_tagging",
        internal_and_reversible: true,
        prohibited: false,
        description: "Remove an internal admin EventTag from an organization (no notifications, 1-click undoable).",
        required_params: %w[event_id tag_name],
        optional_params: %w[],
        undoable: true
      ),
      "add_transaction_tag"    => ActionDef.new(
        name: "add_transaction_tag",
        category: "transaction_tagging",
        internal_and_reversible: true,
        prohibited: false,
        description: "Attach an existing organization Tag to a Ledger::Item (internal, 1-click undoable).",
        required_params: %w[ledger_item_id tag_id],
        optional_params: %w[],
        undoable: true
      ),
      "remove_transaction_tag" => ActionDef.new(
        name: "remove_transaction_tag",
        category: "transaction_tagging",
        internal_and_reversible: true,
        prohibited: false,
        description: "Remove a Tag from a Ledger::Item (internal, 1-click undoable).",
        required_params: %w[ledger_item_id tag_id],
        optional_params: %w[],
        undoable: true
      ),

      # === Sensitive Data Reveal (R7: always requires human approval in HCB) ===
      "reveal_sensitive"       => ActionDef.new(
        name: "reveal_sensitive",
        category: "sensitive_data",
        internal_and_reversible: false,
        prohibited: false,
        description: "Request human approval in HCB to reveal R7 sensitive fields (e.g. bank numbers, DOB, tax ID, home address) on a specific record for 15 minutes.",
        required_params: %w[resource id fields],
        optional_params: %w[],
        undoable: false
      ),

      # === External / Irreversible / Money Movement (A2: always requires human approval) ===
      "create_organization"    => ActionDef.new(
        name: "create_organization",
        category: "organizations",
        internal_and_reversible: false,
        prohibited: false,
        description: "Create a new HCB organization (Event). Can be chained into create_disbursement using $step_id.db_id (A8).",
        required_params: %w[name],
        optional_params: %w[slug description demo_mode is_public],
        undoable: false
      ),
      "create_disbursement"    => ActionDef.new(
        name: "create_disbursement",
        category: "money_movement",
        internal_and_reversible: false,
        prohibited: false,
        description: "Create a transfer (Disbursement) between two HCB organizations. Supports $step_id.db_id references for chained plans (A8).",
        required_params: %w[source_event_id destination_event_id amount_cents name],
        optional_params: %w[should_charge_fee],
        undoable: false
      ),
      "approve_disbursement"   => ActionDef.new(
        name: "approve_disbursement",
        category: "money_movement",
        internal_and_reversible: false,
        prohibited: false,
        description: "Approve a pending inter-organization Disbursement (enforces HCB GovernanceService transfer limits on approval).",
        required_params: %w[id],
        optional_params: %w[],
        undoable: false
      ),
      "reject_disbursement"    => ActionDef.new(
        name: "reject_disbursement",
        category: "money_movement",
        internal_and_reversible: false,
        prohibited: false,
        description: "Reject a pending Disbursement.",
        required_params: %w[id],
        optional_params: %w[rejection_note],
        undoable: false
      ),
      "approve_ach_transfer"   => ActionDef.new(
        name: "approve_ach_transfer",
        category: "money_movement",
        internal_and_reversible: false,
        prohibited: false,
        description: "Approve a pending outbound ACH transfer (enforces HCB GovernanceService transfer limits on approval).",
        required_params: %w[id],
        optional_params: %w[],
        undoable: false
      ),
      "toggle_event_freeze"    => ActionDef.new(
        name: "toggle_event_freeze",
        category: "organizations",
        internal_and_reversible: false,
        prohibited: false,
        description: "Freeze or unfreeze an organization's financial activity.",
        required_params: %w[event_id freeze],
        optional_params: %w[],
        undoable: false
      ),
      "add_comment"            => ActionDef.new(
        name: "add_comment",
        category: "communications",
        internal_and_reversible: false,
        prohibited: false,
        description: "Post a comment on an HCB record (triggers notification emails, so requires human approval per A2).",
        required_params: %w[resource id content],
        optional_params: %w[admin_only],
        undoable: false
      ),

      # === Strictly Prohibited (A15: Account Takeover / Impersonation Prevention) ===
      "impersonate_user"       => ActionDef.new(
        name: "impersonate_user",
        category: "prohibited",
        internal_and_reversible: false,
        prohibited: true,
        description: "PROHIBITED (A15): Agents may never impersonate users.",
        required_params: %w[],
        optional_params: %w[],
        undoable: false
      ),
      "bypass_login"           => ActionDef.new(
        name: "bypass_login",
        category: "prohibited",
        internal_and_reversible: false,
        prohibited: true,
        description: "PROHIBITED (A15): Agents may never bypass user sign-in or generate login codes.",
        required_params: %w[],
        optional_params: %w[],
        undoable: false
      ),
      "change_user_auth"       => ActionDef.new(
        name: "change_user_auth",
        category: "prohibited",
        internal_and_reversible: false,
        prohibited: true,
        description: "PROHIBITED (A15): Agents may never alter a user's sign-in methods, 2FA, passkeys, or email.",
        required_params: %w[],
        optional_params: %w[],
        undoable: false
      ),
      "change_access_level"    => ActionDef.new(
        name: "change_access_level",
        category: "prohibited",
        internal_and_reversible: false,
        prohibited: true,
        description: "PROHIBITED (A15): Agents may never escalate or modify user admin/superadmin roles.",
        required_params: %w[],
        optional_params: %w[],
        undoable: false
      )
    }.freeze

    module_function

    def all
      ACTIONS.values
    end

    def requestable
      ACTIONS.values.reject(&:prohibited?)
    end

    def find(name)
      ACTIONS[name.to_s]
    end

    def find!(name)
      find(name) || raise(Errors::UnknownAction, "Unknown action '#{name}'. Call `discover` with section: 'actions' to list available actions.")
    end
  end
end
