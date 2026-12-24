# frozen_string_literal: true

module AdminMcp
  module ActionRegistry
    class MissingTargetType < ArgumentError; end

    SPONSOR_FIELDS = %w[name contact_email address_line1 address_line2 address_city address_state address_postal_code address_country].freeze
    APPLICATION_TEXT_FIELDS = %w[name description political_description website_url accessibility_notes planning_duration funding_source].freeze
    ADDITIONAL_DASHBOARD = {
      "freeze_organization"                => ["Event", :change_admin_settings?],
      "delete_demo_organization"           => ["Event", :destroy?],
      "update_event_settings"              => ["Event", :change_admin_settings?, %w[plan country postal_code risk_level point_of_contact_id parent_id wire_minimum_exempt custom_fee_cents custom_fee_memo stripe_card_shipping_type]],
      "add_event_to_group"                 => ["Event", :change_admin_settings?, %w[event_group_id]],
      "remove_event_from_group"            => ["Event", :change_admin_settings?, %w[event_group_id]],
      "cancel_invitation"                  => ["OrganizerPositionInvite", :cancel?],
      "resend_invitation"                  => ["OrganizerPositionInvite", :resend?],
      "cancel_ach_transfer"                => ["AchTransfer", :cancel?],
      "approve_wise_transfer"              => ["WiseTransfer", :approve?],
      "reject_wise_transfer"               => ["WiseTransfer", :reject?],
      "reject_paypal_transfer"             => ["PaypalTransfer", :reject?],
      "cancel_disbursement"                => ["Disbursement", :cancel?],
      "request_reimbursement_changes"      => ["Reimbursement::Report", :request_changes?, %w[content]],
      "archive_invoice"                    => ["Invoice", :archive?],
      "unarchive_invoice"                  => ["Invoice", :unarchive?],
      "void_contract"                      => ["Contract", :void?],
      "resend_contract"                    => ["Contract", :void?, %w[party_id]],
      "revoke_workspace"                   => ["GSuite", :update?, %w[reason]],
      "activate_event_application"         => ["Event::Application", :admin_activate?, %w[risk_level]],
      "cancel_recurring_donation"          => ["RecurringDonation", :cancel_for_donor?],
      "update_donation_donor"              => ["Donation", :update?, %w[name anonymous email resend_receipt]],
      "move_reimbursement_expense"         => ["Reimbursement::Expense", :admin_move?, %w[report_id]],
      "update_document"                    => ["Document", :update?, %w[name category]],
      "archive_document"                   => ["Document", :toggle_archive?],
      "unarchive_document"                 => ["Document", :toggle_archive?],
      "delete_document"                    => ["Document", :destroy?],
      "update_event_application"           => ["Event::Application", :update?, APPLICATION_TEXT_FIELDS],
      "archive_event_application"          => ["Event::Application", :archive?],
      "unarchive_event_application"        => ["Event::Application", :unarchive?],
      "create_organization_tag"            => ["Event", :create?, %w[label color emoji]],
      "update_organization_tag"            => ["Tag", :update?, %w[label color emoji]],
      "delete_organization_tag"            => ["Tag", :destroy?],
      "charge_standalone_fee"              => ["Event", :create?, %w[amount_cents memo]],
      "update_card_controls"               => ["StripeCard", :enable_cash_withdrawal?, %w[cash_withdrawal_enabled]],
      "bulk_verify_workspaces"             => [nil, :update?],
      "create_invoice"                     => ["Event", :create?, %w[sponsor_id amount_cents item_description due_date]],
      "approve_organization"               => ["Event", :change_admin_settings?],
      "reject_organization"                => ["Event", :change_admin_settings?],
      "fail_wise_transfer"                 => ["WiseTransfer", :mark_failed?, %w[reason]],
      "fail_paypal_transfer"               => ["PaypalTransfer", :mark_failed?],
      "fulfill_disbursement"               => ["Disbursement", :mark_fulfilled?],
      "cancel_payment"                     => ["Payment", :cancel?],
      "set_running_balance"                => ["User", :change_admin_settings?, %w[running_balance_enabled]],
      "set_workspace_immunity"             => ["GSuite", :update?, %w[immune_to_revocation]],
      "cancel_workspace_revocation"        => ["GSuite", :update?],
      "make_card_design_common"            => ["StripeCard::PersonalizationDesign", :make_common?],
      "make_card_design_unlisted"          => ["StripeCard::PersonalizationDesign", :make_unlisted?],
      "assign_canonical_transaction"       => ["CanonicalTransaction", :show?, %w[event_id]],
      "bulk_map_canonical_transactions"    => ["Event", :change_admin_settings?, %w[transaction_ids]],
      "unmap_canonical_transaction"        => ["CanonicalTransaction", :show?],
      "link_wise_to_canonical_transaction" => ["CanonicalTransaction", :show?, %w[wise_transfer_id]],
      "mark_ledger_audit_reviewed"         => ["Admin::LedgerAudit::Task", :open_admin_pages?],
      "flag_ledger_audit_task"             => ["Admin::LedgerAudit::Task", :open_admin_pages?],
      "create_ledger_audit_task"           => ["Ledger::Item", :open_admin_pages?],
      "assign_organizer_removal"           => ["OrganizerPositionDeletionRequest", :assign?],
      "unassign_organizer_removal"         => ["OrganizerPositionDeletionRequest", :unassign?],
      "close_organizer_removal"            => ["OrganizerPositionDeletionRequest", :close?],
      "reopen_organizer_removal"           => ["OrganizerPositionDeletionRequest", :open?],
      "set_ach_speed"                      => ["AchTransfer", :toggle_speed?, %w[same_day]],
      "update_wire"                        => ["Wire", :update?, %w[memo payment_for]],
      "update_wise_transfer"               => ["WiseTransfer", :update?, %w[payment_for usd_amount_cents]],
      "update_disbursement_category"       => ["Disbursement", :set_transaction_categories?, %w[source_transaction_category_slug destination_transaction_category_slug]],
      "create_event_group"                 => [nil, :change_admin_settings?, %w[name]],
      "delete_event_group"                 => ["Event::Group", :change_admin_settings?],
      "replace_event_groups"               => ["Event", :change_admin_settings?, %w[event_group_ids new_event_group_name]],
      "create_referral_program"            => [nil, :create?, %w[name redirect_to]],
      "create_referral_link"               => ["Referral::Program", :create?, %w[name slug]],
      "reverse_ach_transfer"               => ["AchTransfer", :reverse?, %w[reason description]],
      "create_sponsor"                     => ["Event", :create?, SPONSOR_FIELDS],
      "update_sponsor"                     => ["Sponsor", :update?, SPONSOR_FIELDS],
      "delete_sponsor"                     => ["Sponsor", :destroy?],
      "refund_invoice"                     => ["Invoice", :refund?, %w[amount_cents]],
      "claim_point_of_contact"             => ["Event", :claim_point_of_contact?],
      "toggle_fee_waiver_eligibility"      => ["Event", :toggle_fee_waiver_eligible?],
      "create_raw_transaction"             => [nil, :open_admin_pages?, %w[unique_bank_identifier date memo amount_cents]],
      "reissue_contract"                   => ["Contract", :reissue?, %w[reissue_messages]],
      "issue_standalone_card"              => ["Event", :create_stripe_card?],
      "activate_standalone_card"           => ["StripeCard", :activate?, %w[last4]],
    }.freeze
    DASHBOARD_RULES = {
      "activate_card_grant" => :activate?, "cancel_card_grant" => :cancel?,
      "top_up_card_grant" => :topup?, "withdraw_card_grant" => :withdraw?, "cancel_card" => :cancel?,
      "override_phone_verification" => :change_admin_settings?, "approve_check" => :approve?, "stop_check_payment" => :stop?,
      "retry_reimbursement_payout" => :retry?, "reverse_reimbursement_payout" => :reverse?,
      "send_real_time_ach" => :approve?, "send_wise_transfer" => :mark_sent?, "send_paypal_transfer" => :approve?,
      "verify_workspace" => :update?,
    }.merge(ADDITIONAL_DASHBOARD.transform_values(&:second)).freeze
    DASHBOARD_CREATIONS = %w[create_card_grant create_check].freeze
    REVIEWED_PROVIDER_ACTIONS = %w[issue_standalone_card activate_standalone_card reissue_contract].freeze
    DASHBOARD_MONEY = %w[create_card_grant top_up_card_grant withdraw_card_grant create_check approve_check retry_reimbursement_payout reverse_reimbursement_payout send_real_time_ach send_wise_transfer send_paypal_transfer reverse_ach_transfer charge_standalone_fee].freeze
    INTERNAL = %w[add_internal_comment update_internal_comment delete_internal_comment add_tag remove_tag].freeze
    APPROVAL = %w[
      approve_ach_transfer reject_ach_transfer create_disbursement approve_disbursement create_organization
      approve_reimbursement_report reject_reimbursement_report freeze_card_grant unfreeze_card_grant invite_user
      remove_user_from_organization send_wire approve_event_application reject_event_application lock_user_cards
      unlock_user_cards update_event_public_message update_transfer_limit archive_organization unarchive_organization
      lock_card unlock_card cancel_check refund_donation add_contract_comment unfreeze_organization update_event_name
      toggle_event_transparency void_invoice mark_invoice_paid reject_disbursement approve_workspace submit_check_deposit
      reject_wire reject_check_deposit waive_fee reinstate_fee lock_user_account unlock_user_account edit_workspace
    ].concat(DASHBOARD_RULES.keys, DASHBOARD_CREATIONS).freeze
    PROHIBITED = %w[
      impersonate_user change_user_email change_user_password reset_user_2fa issue_login_code bypass_sign_in
      grant_admin change_access_level promote_user create_api_token create_user_session
    ].freeze
    MONEY_MOVEMENT = (%w[approve_ach_transfer approve_wise_transfer create_disbursement approve_disbursement approve_reimbursement_report send_wire refund_donation refund_invoice] + DASHBOARD_MONEY).freeze
    SUDO_ACTIONS = %w[approve_ach_transfer approve_disbursement approve_reimbursement_report send_wire update_transfer_limit create_check approve_check retry_reimbursement_payout send_real_time_ach approve_wise_transfer reverse_ach_transfer].freeze
    COMMENT_TARGETS = %w[Event AchTransfer Disbursement Ledger::Item CardGrant Reimbursement::Report User HcbCode].freeze
    TARGETS = {
      "add_internal_comment"          => COMMENT_TARGETS,
      "update_internal_comment"       => %w[Comment],
      "delete_internal_comment"       => %w[Comment],
      "add_tag"                       => %w[Ledger::Item],
      "remove_tag"                    => %w[Ledger::Item],
      "approve_ach_transfer"          => %w[AchTransfer],
      "reject_ach_transfer"           => %w[AchTransfer],
      "create_disbursement"           => %w[Event],
      "approve_disbursement"          => %w[Disbursement],
      "reject_disbursement"           => %w[Disbursement],
      "create_organization"           => [],
      "approve_reimbursement_report"  => %w[Reimbursement::Report],
      "reject_reimbursement_report"   => %w[Reimbursement::Report],
      "freeze_card_grant"             => %w[CardGrant],
      "unfreeze_card_grant"           => %w[CardGrant],
      "archive_organization"          => %w[Event],
      "unarchive_organization"        => %w[Event],
      "invite_user"                   => %w[Event],
      "remove_user_from_organization" => %w[OrganizerPosition],
      "send_wire"                     => %w[Wire],
      "reject_wire"                   => %w[Wire],
      "approve_event_application"     => %w[Event::Application],
      "reject_event_application"      => %w[Event::Application],
      "lock_user_cards"               => %w[User],
      "unlock_user_cards"             => %w[User],
      "update_event_public_message"   => %w[Event],
      "update_transfer_limit"         => %w[User],
      "lock_card"                     => %w[StripeCard],
      "unlock_card"                   => %w[StripeCard],
      "cancel_check"                  => %w[IncreaseCheck],
      "refund_donation"               => %w[Donation],
      "add_contract_comment"          => %w[Contract],
      "unfreeze_organization"         => %w[Event],
      "update_event_name"             => %w[Event],
      "toggle_event_transparency"     => %w[Event],
      "void_invoice"                  => %w[Invoice],
      "mark_invoice_paid"             => %w[Invoice],
      "approve_workspace"             => %w[GSuite],
      "submit_check_deposit"          => %w[CheckDeposit],
      "reject_check_deposit"          => %w[CheckDeposit],
      "waive_fee"                     => %w[CanonicalTransaction],
      "reinstate_fee"                 => %w[CanonicalTransaction],
      "lock_user_account"             => %w[User],
      "unlock_user_account"           => %w[User],
      "edit_workspace"                => %w[GSuite],
      "create_card_grant"             => %w[Event],
      "activate_card_grant"           => %w[CardGrant],
      "cancel_card_grant"             => %w[CardGrant],
      "top_up_card_grant"             => %w[CardGrant],
      "withdraw_card_grant"           => %w[CardGrant],
      "cancel_card"                   => %w[StripeCard],
      "override_phone_verification"   => %w[User],
      "create_check"                  => %w[Event],
      "approve_check"                 => %w[IncreaseCheck],
      "stop_check_payment"            => %w[IncreaseCheck],
      "retry_reimbursement_payout"    => %w[Reimbursement::Report],
      "reverse_reimbursement_payout"  => %w[Reimbursement::Report],
      "send_real_time_ach"            => %w[AchTransfer],
      "send_wise_transfer"            => %w[WiseTransfer],
      "send_paypal_transfer"          => %w[PaypalTransfer],
      "verify_workspace"              => %w[GSuite],
    }.merge(ADDITIONAL_DASHBOARD.transform_values { |type,| Array(type) }).freeze
    PARAMETERS = {
      "add_internal_comment"        => %w[content],
      "update_internal_comment"     => %w[content],
      "add_tag"                     => %w[tag_id],
      "remove_tag"                  => %w[tag_id],
      "create_disbursement"         => %w[amount_cents name event_id destination_event_id source_event_id],
      "create_organization"         => %w[name unfreeze],
      "invite_user"                 => %w[email role],
      "reject_event_application"    => %w[rejection_reason rejection_message],
      "update_event_public_message" => %w[public_message],
      "update_transfer_limit"       => %w[amount_cents],
      "unlock_user_cards"           => %w[hours],
      "add_contract_comment"        => %w[content],
      "refund_donation"             => %w[amount_cents],
      "update_event_name"           => %w[name],
      "toggle_event_transparency"   => %w[is_public],
      "mark_invoice_paid"           => %w[reason],
      "submit_check_deposit"        => %w[column_id],
      "reject_check_deposit"        => %w[reason],
      "edit_workspace"              => %w[max_accounts],
      "create_card_grant"           => %w[email amount_cents purpose instructions],
      "top_up_card_grant"           => %w[amount_cents],
      "withdraw_card_grant"         => %w[amount_cents],
      "override_phone_verification" => %w[bypassed],
      "create_check"                => %w[amount_cents memo payment_for payment_recipient_id],
      "send_wise_transfer"          => %w[amount_cents wise_id wise_recipient_id],
      "send_paypal_transfer"        => %w[confirmed_manually_sent],
    }.merge(ADDITIONAL_DASHBOARD.transform_values { |_, _, parameters| parameters || [] }).freeze
    PARAMETER_TYPES = {
      "amount_cents" => "integer", "tag_id" => "integer or string", "unfreeze" => "boolean", "is_public" => "boolean", "max_accounts" => "integer",
      "event_id" => "integer or string", "source_event_id" => "integer or string", "destination_event_id" => "integer or string",
      "bypassed" => "boolean", "confirmed_manually_sent" => "boolean",
      "payment_recipient_id" => "integer or string", "event_group_id" => "integer", "point_of_contact_id" => "integer", "party_id" => "integer",
      "parent_id" => "integer or null", "wire_minimum_exempt" => "boolean", "custom_fee_cents" => "integer", "cash_withdrawal_enabled" => "boolean",
      "sponsor_id" => "integer",
      "event_group_ids" => "array of integers", "transaction_ids" => "array of integers (1–20)", "wise_transfer_id" => "integer",
      "usd_amount_cents" => "integer",
      "hours" => "integer (1–720; defaults to 24)", "running_balance_enabled" => "boolean", "immune_to_revocation" => "boolean",
      "same_day" => "boolean",
      "anonymous" => "boolean", "resend_receipt" => "boolean", "report_id" => "integer",
      "reissue_messages" => "object keyed by contract party role", "last4" => "four-digit string",
    }.freeze
    REVIEW_RULES = {
      "archive_organization" => :toggle_hidden?, "unarchive_organization" => :toggle_hidden?,
      "remove_user_from_organization" => :destroy?, "send_wire" => :send_wire?,
      "approve_event_application" => :admin_approve?, "reject_event_application" => :admin_reject?,
      "lock_user_cards" => :clear_card_locking_suppression?, "unlock_user_cards" => :suppress_card_locking?,
      "update_event_public_message" => :update?,
      "lock_card" => :freeze?, "unlock_card" => :defrost?,
      "refund_donation" => :refund?, "unfreeze_organization" => :change_admin_settings?,
      "update_event_name" => :update?, "toggle_event_transparency" => :update?,
      "void_invoice" => :void?, "mark_invoice_paid" => :manually_mark_as_paid?,
      "waive_fee" => :waive_fee?, "reinstate_fee" => :unwaive_fee?,
    }.merge(DASHBOARD_RULES).freeze

    module_function

    def action_names = TARGETS.keys

    def parameter_reference
      action_names.map do |name|
        keys = PARAMETERS.fetch(name, [])
        fields = keys.map { |key| "#{key}: #{PARAMETER_TYPES.fetch(key, 'string')}" }
        "#{name}: #{fields.presence&.join(', ') || 'none'}"
      end.join("; ")
    end

    def classify(action_name)
      return :internal_reversible if INTERNAL.include?(action_name)
      return :requires_approval if APPROVAL.include?(action_name)
      return :prohibited if PROHIBITED.include?(action_name)

      raise ArgumentError, "Unknown action"
    end

    def classify_risk(action_name:, parameters:, user: nil)
      moves_money = MONEY_MOVEMENT.include?(action_name) || (action_name == "update_wise_transfer" && parameters.key?("proposed_usd_amount_cents"))
      large = reviewed_risk_amount(parameters) >= 100_000
      reasons = []
      reasons << "Financial amount of $1,000 or more" if large
      reasons << "ACH transfer approval" if action_name == "approve_ach_transfer"
      reasons << "Manual bank transaction entry" if action_name == "create_raw_transaction"
      high = reasons.any?
      reasons << "Money movement" if !high && moves_money
      reasons << "Organization creation" if action_name == "create_organization"
      reasons << "Card access change" if action_name.in?(%w[freeze_card_grant unfreeze_card_grant lock_user_cards unlock_user_cards lock_card unlock_card])
      reasons << "Organization financial access change" if action_name.in?(%w[freeze_organization unfreeze_organization]) || parameters["unfreeze"]
      reasons << "Organization deletion" if action_name == "delete_demo_organization"
      reasons << "Rejection" if action_name.start_with?("reject_")
      reasons << "First time approving this action type" if user && !AuditLog.exists?(approved_by_user_id: user.id, action_name:)
      risk_level = if high
                     "high"
                   elsif reasons.empty?
                     "routine"
                   else
                     "elevated"
                   end
      { risk_level:, risk_reasons: reasons }
    end

    def risk_amount_cents(*sources)
      sources.flat_map do |source|
        source.filter_map do |key, value|
          next unless key.to_s.match?(/(?:\A|_)(?:amount|total|limit|fee)_cents\z/) && (value.is_a?(Numeric) || value.to_s.match?(/\A-?\d+(?:\.\d+)?\z/))

          value.to_i.abs
        end
      end.max.to_i
    end

    def reviewed_risk_amount(facts)
      facts.fetch("risk_amount_cents") { risk_amount_cents(facts) }
    end

    def resolve_target(action_name, type, id)
      types = TARGETS.fetch(action_name)
      return if types.empty? && type.blank? && id.blank?
      raise MissingTargetType, "Missing target_type for #{action_name}" if types.any? && type.blank?

      type = "Contract" if types.include?("Contract") && type.to_s.start_with?("Contract::")
      type = types.find { |name| [name, name.underscore.tr("/", "_")].include?(type) }
      raise ArgumentError, "Invalid target type" unless type

      type.constantize.find(id)
    end

    def parameters_for(action_name, parameters)
      params = parameters.stringify_keys
      raise ArgumentError, "Unsupported action parameters" unless (params.keys - PARAMETERS.fetch(action_name, [])).empty?

      params
    end

    def authorize!(action_name, target, parameters, user:, destination: nil, user_session: nil)
      raise Authz::Forbidden if user.locked? || classify(action_name) == :prohibited

      checker = Authz.for(user, user_session:)
      case action_name
      when *DASHBOARD_CREATIONS
        record = dashboard_record(action_name, target, parameters, user)
        checker.authorize!(record.payment_recipient, to: :show?) if record.is_a?(IncreaseCheck)
        checker.authorize!(record, to: :create?)
      when "add_contract_comment"
        checker.authorize!(Contract, to: :create?)
        checker.authorize!(Comment.new(commentable: target, user:, admin_only: true), to: :create?)
      when "cancel_check", "reject_wire"
        checker.authorize!(target, to: :reject?)
      when "approve_workspace", "edit_workspace"
        checker.authorize!(target, to: :update?)
      when "lock_user_account", "unlock_user_account"
        checker.authorize!(target, to: :change_admin_settings?)
        raise Authz::Forbidden if target == user || (target.superadmin? && action_name == "lock_user_account")
        raise Authz::Forbidden if target.admin? && (!user.superadmin? || (user_session && !checker.allowed_to?(:lock_admin_accounts?, target)))
      when "submit_check_deposit", "reject_check_deposit"
        raise Authz::Forbidden unless user.admin?
      when "add_internal_comment"
        raise Authz::Forbidden unless user.admin?

        checker.authorize!(target, to: :show?)
        checker.authorize!(Comment.new(commentable: target, user:, admin_only: true), to: :create?)
      when "update_internal_comment", "delete_internal_comment"
        raise Authz::Forbidden unless user.admin? && target.admin_only?

        checker.authorize!(target.commentable, to: :show?)
        checker.authorize!(target, to: action_name == "update_internal_comment" ? :update? : :destroy?)
      when "add_tag", "remove_tag"
        tag = Tag.find(parameters.fetch("tag_id"))
        checker.authorize!(target, to: :show?)
        checker.authorize!(tag, to: :toggle_tag?)
        raise Authz::Forbidden unless checker.policy_for(record: target).toggle_tag?(tag)
      when "create_disbursement"
        checker.authorize!(disbursement_for(target, parameters, destination:), to: :create?)
      when "create_organization"
        checker.authorize!(Event, to: :create?)
        checker.authorize!(Event.new, to: :change_admin_settings?) if parameters["unfreeze"]
      when "freeze_card_grant", "unfreeze_card_grant"
        checker.authorize!(target, to: :show?)
        checker.authorize!(target.stripe_card || raise(ArgumentError, "No issued card"), to: action_name == "freeze_card_grant" ? :freeze? : :defrost?)
      when "invite_user"
        checker.authorize!(invite_service(target, parameters, user).model, to: :create?)
      when "update_transfer_limit"
        raise Authz::Forbidden unless user.admin? && user.superadmin?

        checker.authorize!(transfer_limit(target), to: :update?) if user_session
      when "resend_contract"
        checker.authorize!(target.parties.find(parameters.fetch("party_id")), to: :resend?)
      when "update_donation_donor"
        checker.authorize!(target, to: :update?)
        checker.authorize!(target, to: :update_email?) if parameters.key?("email")
        checker.authorize!(target, to: :resend_receipt?) if parameters["resend_receipt"]
      when "move_reimbursement_expense"
        checker.authorize!(target, to: :admin_move?)
        checker.authorize!(target, to: :update?)
        checker.authorize!(target.dup.tap { |expense| expense.report = expense_destination(parameters) }, to: :update?)
      when "create_organization_tag"
        checker.authorize!(target, to: :create?, with: TagPolicy)
      when "charge_standalone_fee"
        checker.authorize!(target.fees.build, to: :create?)
      when "revoke_workspace"
        checker.authorize!(GSuite::Revocation.new(g_suite_id: target.id), to: :create?)
      when "bulk_verify_workspaces"
        raise Authz::Forbidden unless user.admin?
      when "create_event_group", "delete_event_group", "replace_event_groups"
        raise Authz::Forbidden unless user.admin?

        checker.authorize!(target, to: :change_admin_settings?) if target.is_a?(Event)
      when "create_raw_transaction"
        raise Authz::Forbidden unless user.admin?

        checker.authorize!(:staff, to: :open_admin_pages?)
      when "issue_standalone_card"
        checker.authorize!(target, to: :create_stripe_card?)
        raise Authz::Forbidden if user.locked?
      when "activate_standalone_card"
        checker.authorize!(target, to: :activate?)
        raise Authz::Forbidden unless target.user == user && target.last4.present? && target.last4 == parameters["last4"]
      when "create_referral_program", "create_referral_link"
        checker.authorize!(referral_record(action_name, target, parameters, user), to: :create?)
      when "assign_canonical_transaction", "set_workspace_immunity", "bulk_map_canonical_transactions", "unmap_canonical_transaction",
           "link_wise_to_canonical_transaction", "mark_ledger_audit_reviewed", "flag_ledger_audit_task", "create_ledger_audit_task"
        checker.authorize!(:staff, to: :open_admin_pages?)
        raise Authz::Forbidden unless user.admin?
      when "cancel_workspace_revocation"
        checker.authorize!(target.revocation || raise(ArgumentError, "No Workspace revocation to cancel"), to: :destroy?)
      when "create_invoice"
        checker.authorize!(target, to: :create?, with: InvoicePolicy)
      when "create_sponsor"
        checker.authorize!(Sponsor.new(event: target, **parameters.symbolize_keys), to: :create?)
      when "update_event_settings"
        checker.authorize!(target, to: :change_admin_settings?)
        raise Authz::Forbidden if parameters.key?("parent_id") && !Flipper.enabled?(:parent_event_assignment_2025_09_18, user)

        if parameters.key?("wire_minimum_exempt")
          checker.authorize!(target, to: :enable_feature?)
          checker.authorize!(:staff, to: :toggle_any_feature_flag?)
        end
        checker.authorize!(target.fees.build, to: :create?) if parameters.key?("custom_fee_cents")
      else
        rule = REVIEW_RULES.fetch(action_name) { action_name == "approve_reimbursement_report" ? :admin_approve? : :"#{action_name.split('_').first}?" }
        if action_name.in?(%w[add_event_to_group remove_event_from_group]) && !user.admin?
          raise Authz::Forbidden
        end

        checker.authorize!(target, to: rule)
        if action_name.in?(%w[approve_disbursement reject_disbursement]) && target.repayment_split_id?
          raise ArgumentError, "Review repayment splits on the HCB transfer dashboard"
        end
      end
    end

    def execution_effect(action_name)
      case action_name
      when "revoke_workspace" then "Schedules a revocation warning; it does not delete the Workspace immediately."
      when "set_workspace_immunity" then "Enabling revocation immunity also cancels an existing Workspace revocation."
      when "send_paypal_transfer" then "Records a manually sent PayPal payment; HCB does not send it."
      when "send_wise_transfer" then "Records the actual amount and reference for a transfer sent in Wise; HCB does not send it."
      when "stop_check_payment" then "Requests a stop-payment on an issued check."
      when "create_check" then "Creates a pending check for the selected saved recipient; it does not issue or mail the check."
      when "send_real_time_ach" then "Sends a pending, unscheduled ACH via Column's realtime rail."
      when "retry_reimbursement_payout" then "Requeues a failed payout for the next nightly payout run."
      when "reverse_reimbursement_payout" then "Reverses a failed reimbursement and its payout bookkeeping."
      when "override_phone_verification" then "Changes the phone verification exception for card issuance; it does not verify the phone or change sign-in."
      when "create_disbursement" then "Creates a disbursement in reviewing state; does not release external funds immediately."
      when "approve_disbursement" then "Approves or schedules the existing disbursement for processing."
      when "reject_disbursement" then "Rejects the disbursement without releasing funds. Review repayment splits in the HCB dashboard."
      when "approve_workspace" then "Queues retrieval of the Google Workspace verification key, as in the staff dashboard."
      when "submit_check_deposit" then "Verifies the existing Column check and marks a manually submitted deposit as submitted."
      when "freeze_card_grant" then "Freezes the grant's issued Stripe card so it cannot authorize new charges."
      when "unfreeze_card_grant" then "Restores the grant's issued Stripe card so it can authorize charges again, subject to its spending controls."
      when "approve_ach_transfer" then "Approves the ACH for sending or schedules it for its existing date."
      when "reject_ach_transfer" then "Rejects the ACH without sending it."
      when "cancel_check" then "Rejects a pending check without printing or sending it. Read-only legacy checks cannot be canceled."
      when "send_wire" then "Sends the existing wire through Column if the provider is available."
      when "reject_wire" then "Rejects an unsent wire and releases its pending ledger hold."
      when "reject_check_deposit" then "Rejects a check awaiting manual submission and declines its pending ledger entry."
      when "waive_fee" then "Waives the transaction's HCB revenue fee."
      when "reinstate_fee" then "Reinstates the transaction's HCB revenue fee at the organization's current rate."
      when "lock_user_account" then "Locks the user account, ends all sessions, revokes API access, and freezes active cards."
      when "unlock_user_account" then "Unlocks the user account without restoring revoked API access or unfreezing cards."
      when "edit_workspace" then "Updates the Workspace's account limit."
      when "archive_organization" then "Hides the organization from dashboard listings; it does not freeze finances."
      when "unarchive_organization" then "Restores the organization to dashboard listings."
      when "lock_user_cards" then "Clears any card-locking exception and reapplies receipt-locking rules."
      when "unlock_user_cards" then "Suppresses receipt-based card locking for the reviewed duration and reevaluates the lock."
      when "invite_user" then "Sends a team invitation with the reviewed role; it does not grant access before acceptance."
      when "remove_user_from_organization" then "Removes the team position and cancels that member's non-grant cards for the organization."
      when "unfreeze_organization" then "Removes the financial freeze using the same organization validations as the dashboard."
      when "toggle_event_transparency" then "Changes whether the organization's finances are public."
      when "refund_donation" then "Refunds the specified amount of a settled donation through Stripe."
      when "refund_invoice" then "Refunds the reviewed amount of a settled invoice through Stripe."
      when "reverse_ach_transfer" then "Requests a reversal of a deposited ACH through Column; it does not settle the returned funds."
      when "create_raw_transaction" then "Records a manual bank transaction for reconciliation; it does not move money."
      when "reissue_contract" then "Voids the current contract and sends a replacement to its parties."
      when "update_donation_donor" then "Updates a one-time donor and queues a replacement receipt if requested and eligible."
      when "move_reimbursement_expense" then "Moves the expense to an existing draft report and resets its approval. It does not initiate a payout."
      when "delete_document" then "Removes the document from dashboard listings."
      when "archive_event_application" then "Archives the application and voids its existing contract if it can be voided."
      when "unarchive_event_application" then "Unarchives the application and sends a contract if it is approved and has none."
      when "delete_organization_tag" then "Deletes the tag and removes it from all tagged transactions."
      when "charge_standalone_fee" then "Charges a manual fee to the organization without editing its settings."
      when "issue_standalone_card" then "Issues a virtual card to the signed-in reviewer. The reviewer must already have a Stripe cardholder."
      when "activate_standalone_card" then "Activates the reviewer's physical card for the first time."
      when "mark_invoice_paid" then "Closes the invoice (including on Stripe if linked) and records an out-of-band payment in HCB."
      end
    end

    def enforce_scope!(context, action_name, target, parameters)
      return if context.connection.scoped_records.blank?

      raise Authz::Forbidden if action_name == "make_card_design_common"

      records = case target
                when nil then []
                when Disbursement then [target.source_event, target.event]
                when Comment then [scope_record(target.commentable)]
                else [scope_record(target)]
                end
      if action_name == "create_disbursement"
        records << disbursement_for(target, parameters).event
      else
        records.concat(related_records(action_name, parameters))
      end
      raise Authz::Forbidden if records.empty? || records.any? { |record| !record || !context.record_in_scope?(record) }
    end

    def related_records(action_name, parameters)
      case action_name
      when "create_disbursement"
        id = parameters["destination_event_id"] || parameters["event_id"]
        id ? [Event.find(id)] : []
      when "update_event_settings" then parameters["parent_id"] ? [Event.find(parameters["parent_id"])] : []
      when "assign_canonical_transaction" then [Event.find(parameters.fetch("event_id"))]
      when "bulk_map_canonical_transactions" then bulk_mapping_records(parameters)
      when "link_wise_to_canonical_transaction" then [WiseTransfer.find(parameters.fetch("wise_transfer_id"))]
      when "move_reimbursement_expense" then [expense_destination(parameters)]
      else []
      end
    end

    def scope_record(target)
      target = target.ledger_item if target.is_a?(Admin::LedgerAudit::Task)
      target = target.report if target.is_a?(Reimbursement::Expense)
      return target unless target.is_a?(Ledger::Item)

      target.primary_ledger&.card_grant || target.primary_ledger&.event
    end

    def facts(action_name, target, parameters, destination: nil)
      details = action_facts(action_name, target, parameters, destination:)
      amounts = %i[amount_cents].filter_map do |method|
        [method, target.public_send(method)] if target.respond_to?(method)
      end.to_h
      amounts[:amount_cents] = target.amount_to_reimburse_cents if target.is_a?(Reimbursement::Report)
      if target.is_a?(Disbursement) || target.is_a?(AchTransfer) || target.is_a?(IncreaseCheck) || target.is_a?(Donation)
        amounts[:amount_cents] ||= target.amount
      end
      amounts[:total_cents] = target.total if target.is_a?(Invoice)
      if action_name == "bulk_map_canonical_transactions"
        amounts[:total_cents] = bulk_mapping_records(parameters).sum { |transaction| transaction.amount_cents.abs }
      end
      local_amount = risk_amount_cents(details, parameters, amounts)
      currency = if action_name.in?(%w[send_wire reject_wire approve_wise_transfer])
                   "USD"
                 else
                   details["currency"] || target.try(:currency)
                 end
      if currency.present? && currency.to_s != "USD"
        usd_amount = risk_amount_cents(details.slice("usd_amount_cents", "proposed_usd_amount_cents"), parameters.slice("usd_amount_cents"))
        usd_amount = [usd_amount, target.usd_amount_cents_or_quoted.to_i.abs].max if target.is_a?(WiseTransfer)
        local_amount = if usd_amount.positive?
                         usd_amount
                       elsif local_amount.positive?
                         100_000
                       else
                         0
                       end
      end
      details["risk_amount_cents"] = local_amount
      details
    end

    def action_facts(action_name, target, parameters, destination: nil)
      case action_name
      when *DASHBOARD_CREATIONS, *DASHBOARD_RULES.keys
        dashboard_facts(action_name, target, parameters)
      when "create_organization"
        unfreeze = parameters.fetch("unfreeze", false)
        raise ArgumentError, "unfreeze must be a boolean" unless [true, false].include?(unfreeze)

        { "recipient" => parameters.fetch("name") }.tap { |details| details["unfreeze"] = true if unfreeze }
      when "create_disbursement"
        transfer = disbursement_for(target, parameters, destination:)
        { "amount_cents" => transfer.amount, "recipient" => transfer.event.name, "recipient_id" => transfer.event_id, "source" => target.name }
      when "approve_ach_transfer", "reject_ach_transfer"
        { "amount_cents" => target.amount, "recipient" => target.recipient_name, "source" => target.event.name, "record_version" => target.updated_at.iso8601(6) }
      when "approve_disbursement", "reject_disbursement"
        { "amount_cents" => target.amount, "recipient" => target.event.name, "recipient_id" => target.event_id, "source" => target.source_event.name }
      when "approve_workspace"
        { "recipient" => target.domain, "source" => target.event.name, "record_version" => target.updated_at.iso8601(6) }
      when "edit_workspace"
        limit = parameters.fetch("max_accounts")
        raise ArgumentError, "Account limit must be a positive integer" unless limit.is_a?(Integer) && limit.positive?

        { "recipient" => target.domain, "record" => "Account limit: #{target.max_accounts} → #{limit}", "record_version" => target.updated_at.iso8601(6) }
      when "lock_user_account", "unlock_user_account"
        { "recipient" => target.name, "record" => "User ##{target.id}", "locked" => target.locked?, "role" => target.access_level }
      when "unlock_user_cards"
        hours = parameters.fetch("hours", 24)
        raise ArgumentError, "Hours must be an integer from 1 to 720" unless hours.is_a?(Integer) && hours.between?(1, 720)

        { "recipient" => target.name, "record" => "Suppress card locking for #{hours} hours" }
      when "submit_check_deposit"
        column_id = parameters.fetch("column_id")
        raise ArgumentError, "Invalid Column check ID" unless column_id.is_a?(String) && column_id.match?(/\A[a-z]+_[A-Za-z0-9]+\z/)

        { "amount_cents" => target.amount_cents, "source" => target.event.name, "record" => column_id, "record_version" => target.updated_at.iso8601(6),
          "provider_mode" => column_provider_mode(target)
}
      when "reject_check_deposit"
        reason = parameters.fetch("reason")
        raise ArgumentError, "Unknown check rejection reason" unless CheckDeposit.rejection_reasons.key?(reason)

        { "amount_cents" => target.amount_cents, "source" => target.event.name, "record" => reason, "record_version" => target.updated_at.iso8601(6) }
      when "waive_fee", "reinstate_fee"
        fee = target.fee || raise(ArgumentError, "Transaction has no HCB fee")
        old_cents = fee.amount_cents_as_decimal
        new_cents = action_name == "waive_fee" ? 0 : BigDecimal(target.amount_cents.to_s) * BigDecimal(target.event.revenue_fee.to_s)
        change = "Fee: #{Money.from_cents(old_cents, 'USD').format} → #{Money.from_cents(new_cents, 'USD').format}"
        {
          "amount_cents" => target.amount_cents, "source" => target.event.name, "record" => "Transaction ##{target.id}",
          "fee_cents" => old_cents.to_s, "fee_reason" => fee.reason, "proposed_fee_cents" => new_cents.to_s, "fee_change" => change,
        }
      when "approve_reimbursement_report", "reject_reimbursement_report"
        { "amount_cents" => target.amount_to_reimburse_cents, "currency" => target.currency, "recipient" => target.user.name, "recipient_id" => target.user_id, "source" => target.event&.name }
      when "freeze_card_grant", "unfreeze_card_grant"
        { "recipient" => target.user&.name || target.event.name, "recipient_id" => target.user_id, "source" => target.event.name, "card_id" => target.stripe_card_id }
      when "send_wire", "reject_wire"
        { "amount_cents" => target.usd_amount_cents, "recipient" => target.recipient_name, "source" => target.event.name, "record_version" => target.updated_at.iso8601(6) }.tap do |details|
          details["provider_mode"] = column_provider_mode(target) if action_name == "send_wire"
        end
      when "invite_user"
        { "recipient" => parameters.fetch("email"), "record" => "#{target.name} (#{parameters.fetch('role', 'member')})" }
      when "remove_user_from_organization"
        { "recipient" => target.user.name, "source" => target.event.name, "record" => "Organizer position ##{target.id}" }
      when "update_transfer_limit"
        { "amount_cents" => parameters.fetch("amount_cents"), "recipient" => target.name, "record" => "User ##{target.id}" }
      when "cancel_check"
        { "amount_cents" => target.amount, "recipient" => target.recipient_name, "record_version" => target.updated_at.iso8601(6) }
      when "refund_donation"
        amount = parameters.fetch("amount_cents")
        raise ArgumentError, "Refund must be positive integer cents within the donation amount" unless amount.is_a?(Integer) && amount.positive? && amount <= target.amount

        { "amount_cents" => amount, "recipient" => target.event.name, "record" => "Donation ##{target.id}", "record_version" => target.updated_at.iso8601(6) }
      when "void_invoice", "mark_invoice_paid"
        { "amount_cents" => target.total, "recipient" => target.sponsor.name, "record" => "Invoice ##{target.id}", "record_version" => target.updated_at.iso8601(6) }
      when "update_event_name"
        { "recipient" => target.name, "record" => "New name: #{parameters.fetch('name')}" }
      when "toggle_event_transparency"
        public_status = parameters.fetch("is_public")
        raise ArgumentError, "is_public must be a boolean" unless [true, false].include?(public_status)

        { "recipient" => target.name, "record" => public_status ? "Make finances public" : "Make finances private" }
      when "add_tag", "remove_tag"
        tag = Tag.find(parameters.fetch("tag_id"))
        { "recipient" => tag.event.name, "tag" => tag.label, "record" => "#{target.class.name} ##{target.id}" }
      else
        parent = target.is_a?(Comment) ? target.commentable : target
        { "recipient" => parent.try(:name) || parent.try(:event)&.name, "record" => "#{target.class.name} ##{target.id}" }
      end
    end

    def summarize_item(action_name:, target:, parameters:, destination: nil)
      details = facts(action_name, target, parameters.stringify_keys, destination:)
      amount = details["amount_cents"] && Money.from_cents(details["amount_cents"], details["currency"] || "USD").format(with_currency: true)
      proposed_usd = Money.from_cents(details["proposed_usd_amount_cents"], "USD").format(with_currency: true) if details["proposed_usd_amount_cents"]
      [action_name.humanize, amount, ("USD amount: #{proposed_usd}" if proposed_usd), ("to #{details['recipient']}" if details["recipient"]), ("from #{details['source']}" if details["source"]), details["tag"], details["record"], details["fee_change"]].compact.join(" ")
    end

    def execute_action!(action_name:, target:, parameters:, acting_user:, connection:, approved_by: nil, approval_item: nil, agent_reason: nil, reviewed_facts: nil, user_session: nil)
      classification = classify(action_name)
      context = Context.new(connection:)
      policy = context.effective_action_policy(action_name, classification)
      raise Authz::Forbidden if policy == "block" || (policy == "require_approval" && approved_by.nil?)

      parameters = parameters_for(action_name, parameters)
      AuditLog.transaction(requires_new: true) do
        target&.reload(lock: "FOR NO KEY UPDATE")
        case action_name
        when "bulk_map_canonical_transactions"
          bulk_mapping_records(parameters, lock: true)
        when "link_wise_to_canonical_transaction"
          WiseTransfer.lock.find(parameters.fetch("wise_transfer_id"))
        when "move_reimbursement_expense"
          Reimbursement::Report.where(id: [target.reimbursement_report_id, parameters.fetch("report_id")]).order(:id).lock.load
          target.association(:report).reset
        end
        enforce_scope!(context, action_name, target, parameters)
        authorize!(action_name, target, parameters, user: context.effective_user)
        raise Authz::Forbidden if action_name == "update_transfer_limit" && (!user_session || user_session.user_id != acting_user.id)

        authorize!(action_name, target, parameters, user: acting_user, user_session:)
        target.fee&.lock! if action_name.in?(%w[waive_fee reinstate_fee])
        check_recipient(target, parameters).lock! if action_name == "create_check"
        reviewed_facts ||= approval_item&.parameters&.fetch("reviewed_facts")
        if approved_by && approval_item
          current_facts = facts(action_name, target, parameters)
          if current_facts.except("risk_amount_cents") != reviewed_facts.except("risk_amount_cents")
            raise ArgumentError, "The reviewed details changed; submit a new request"
          end

          current_amount = reviewed_risk_amount(current_facts)
          if current_amount >= 100_000 && current_amount > reviewed_risk_amount(reviewed_facts)
            raise ArgumentError, "The reviewed amount changed; submit a new request"
          end
        end

        status_access = ActionStatusVisibility.capture(target, context:) if approval_item&.target_id
        before = action_name == "create_disbursement" || DASHBOARD_CREATIONS.include?(action_name) ? {} : state(action_name, target, parameters)
        result, outcome, provider_details = if action_name == "bulk_verify_workspaces"
                                              verify_workspaces!(reviewed_facts)
                                            else
                                              perform!(action_name, target, parameters, acting_user, connection.user, user_session:,
                                                                                                                      provider_mode: reviewed_facts&.fetch("provider_mode", nil))
                                            end
        if status_access && !outcome
          current_target = target.class.find_by(id: target.id)
          unless current_target && ActionStatusVisibility.readable?(current_target, context:)
            approval_item.parameters[ActionStatusVisibility::HISTORY_KEY] = status_access
          end
        end
        after = state(action_name, result, parameters)
        after.merge!(audit_details(action_name, result, parameters, reviewed_facts || {}))
        after["outcome"] = outcome if outcome
        after.merge!(provider_details) if provider_details
        log = AuditLog.create!(
          connection:, user: connection.user, action_name:, target_type: result&.class&.name, target_id: result&.id,
          before_state: before, after_state: after, needed_approval: approved_by.present?,
          reversible: classification == :internal_reversible && before != after,
          approved_by_user: approved_by, approval_item:, agent_reason:
        )
        { id: result&.id, audit_log_id: log.id, target_type: log.target_type, target_id: log.target_id, outcome: outcome || "executed" }.merge(provider_details || {})
      end
    end

    def undo_audit_log!(audit_log, acting_user:)
      audit_log.with_lock do
        raise Authz::Forbidden unless audit_log.user_id == acting_user.id && audit_log.reversible?
        raise ArgumentError, "This action was already undone" if audit_log.undone_at?

        case audit_log.action_name
        when "add_internal_comment", "update_internal_comment", "delete_internal_comment"
          undo_comment!(audit_log, acting_user)
        when "add_tag", "remove_tag"
          item = Ledger::Item.lock.find(audit_log.target_id)
          params = audit_log.after_state.slice("tag_id")
          inverse = audit_log.action_name == "add_tag" ? "remove_tag" : "add_tag"
          authorize!(inverse, item, params, user: acting_user)
          current_state = state(inverse, item, params)
          expected = audit_log.after_state
          raise ArgumentError, "Tag state changed since this action" unless current_state.slice(*expected.keys) == expected

          if inverse == "add_tag"
            item.ledger_item_tags.create!(tag_id: params.fetch("tag_id"), created_at: audit_log.before_state["tagged_at"])
          else
            perform!(inverse, item, params, acting_user, acting_user)
          end
        else raise ArgumentError, "Action cannot be undone"
        end
        audit_log.update!(undone_at: Time.current, undone_by_user: acting_user)
      end
    end

    def disbursement_for(source, parameters, destination: nil)
      destination_id = parameters["destination_event_id"] || parameters["event_id"]
      raise ArgumentError, "Source does not match the target organization" if parameters["source_event_id"] && parameters["source_event_id"].to_s != source.id.to_s

      amount = parameters.fetch("amount_cents")
      raise ArgumentError, "Amount must be positive integer cents" unless amount.is_a?(Integer) && amount.positive?

      event = destination || Event.find(destination_id)
      raise ArgumentError, "Destination must be a different organization" if source == event

      Disbursement.new(source_event: source, event:, name: parameters.fetch("name"), amount:, transfer_type: :transfer)
    end

    def invite_service(event, parameters, user)
      role = parameters.fetch("role", "member")
      raise ArgumentError, "Invalid team role" unless OrganizerPosition.roles.key?(role)

      OrganizerPositionInviteService::Create.new(event:, sender: user, user_email: parameters.fetch("email"), role:)
    end

    def transfer_limit(user)
      Governance::Admin::Transfer::Limit.find_or_initialize_by(user:)
    end

    def state(action_name, target, parameters)
      return dashboard_state(action_name, target, parameters) if DASHBOARD_CREATIONS.include?(action_name) || DASHBOARD_RULES.key?(action_name)

      case target
      when Comment
        { "content" => target.content, "deleted" => target.deleted?, "admin_only" => target.admin_only?, "updated_at" => target.updated_at.iso8601(6) }
      when Ledger::Item
        return {} unless %w[add_tag remove_tag].include?(action_name)

        tag_id = Tag.find(parameters.fetch("tag_id")).id
        link = target.ledger_item_tags.find_by(tag_id:)
        tagged_at = link&.created_at&.iso8601(6)
        tag_state = { "tag_id" => tag_id, "tagged" => link.present?, "tagged_at" => tagged_at }
        if action_name == "remove_tag" && link
          tag_state["added_by_mcp"] = AuditLog.where(action_name: "add_tag", target_type: Ledger::Item.name, target_id: target.id, undone_at: nil)
                                              .where("after_state @> ?", tag_state.slice("tag_id", "tagged_at").to_json).exists?
        end
        tag_state
      else
        return {} unless target

        case action_name
        when "add_internal_comment", "add_contract_comment" then {}
        when "invite_user"
          target.is_a?(OrganizerPositionInvite) ? { "email" => target.user.email, "role" => target.role } : {}
        when "create_disbursement"
          { "status" => target.aasm_state, "amount_cents" => target.amount, "destination_event_id" => target.event_id, "destination_event_name" => target.event.name }
        when "create_organization", "unfreeze_organization" then { "financially_frozen" => target.financially_frozen? }
        when "update_event_name" then { "name" => target.name }
        when "toggle_event_transparency" then { "is_public" => target.is_public? }
        when "lock_card", "unlock_card" then { "card_status" => target.stripe_status }
        when "lock_user_account", "unlock_user_account" then { "locked" => target.locked? }
        when "edit_workspace" then { "max_accounts" => target.max_accounts }
        when "void_invoice", "mark_invoice_paid"
          { "status" => target.aasm_state, "manually_marked_as_paid_at" => target.manually_marked_as_paid_at&.iso8601 }
        when "archive_organization", "unarchive_organization" then { "hidden" => target.hidden? }
        when "update_event_public_message" then { "public_message" => target.public_message }
        when "lock_user_cards", "unlock_user_cards"
          { "cards_locked" => target.cards_locked?, "suppressed_until" => target.card_locking_suppressed_until&.iso8601 }
        when "update_transfer_limit" then { "amount_cents" => transfer_limit(target).amount_cents }
        when "remove_user_from_organization" then { "removed" => target.deleted? }
        when "waive_fee", "reinstate_fee"
          fee = target.fee.reload
          { "fee_cents" => fee.amount_cents_as_decimal.to_s, "fee_reason" => fee.reason }
        when "reject_check_deposit" then { "status" => target.increase_status, "rejection_reason" => target.rejection_reason }
        else
          { "status" => target.try(:aasm_state) || target.try(:status), "card_status" => target.try(:stripe_card)&.stripe_status }.compact
        end
      end
    end

    def undo_comment!(log, user)
      comment = Comment.with_deleted.lock.find(log.target_id)
      action = log.action_name == "add_internal_comment" ? "delete_internal_comment" : "update_internal_comment"
      authorize!(action, comment, {}, user:)
      raise ArgumentError, "Comment changed since this action" unless state(action, comment, {}) == expected_comment_state(log)

      case log.action_name
      when "add_internal_comment" then comment.destroy!
      when "update_internal_comment" then comment.update!(content: log.before_state.fetch("content"))
      when "delete_internal_comment" then comment.recover!
      end
      return if log.action_name == "add_internal_comment"

      history = AuditLog.where(target_type: "Comment", target_id: log.target_id, undone_at: nil, action_name: INTERNAL.grep(/internal_comment/))
                        .where(id: ...log.id).order(id: :desc)
      prior = history.first
      if prior && expected_comment_state(prior) == log.before_state.except("comment_id")
        prior.update!(metadata: prior.metadata.merge("updated_at_after_undo" => comment.updated_at.iso8601(6)))
      end
      if comment.id != log.target_id
        history.each do |entry|
          entry.update!(target_id: comment.id, after_state: entry.after_state.merge("comment_id" => comment.id))
        end
      end
    end

    def expected_comment_state(log)
      log.after_state.except("comment_id").merge(log.metadata.slice("updated_at_after_undo").transform_keys { "updated_at" })
    end

    def perform!(action_name, target, parameters, actor, requester, user_session: nil, provider_mode: nil)
      case action_name
      when *DASHBOARD_CREATIONS, *DASHBOARD_RULES.keys
        return perform_dashboard!(action_name, target, parameters, actor, user_session:, provider_mode:)
      when "add_internal_comment", "add_contract_comment"
        return [Comment.create!(commentable: target, content: parameters.fetch("content"), user: requester, admin_only: true, skip_notification_email: true)]
      when "update_internal_comment"
        target.update!(content: parameters.fetch("content"))
      when "delete_internal_comment"
        target.destroy!
        return [Comment.with_deleted.find(target.id)]
      when "add_tag", "remove_tag"
        tag = Tag.find(parameters.fetch("tag_id"))
        if action_name == "add_tag"
          target.tags << tag unless target.tags.exists?(tag.id)
        else
          target.tags.delete(tag)
        end
      when "create_organization"
        organization = EventService::Create.new(name: parameters.fetch("name"), point_of_contact_id: requester.id, is_public: false, is_indexable: false).run
        organization.update!(financially_frozen: false) if parameters["unfreeze"]
        return [organization]
      when "create_disbursement"
        transfer = disbursement_for(target, parameters)
        if transfer.source_event.financially_frozen? || transfer.event.financially_frozen?
          raise ArgumentError, "A source or destination organization is financially frozen; review it in the HCB dashboard before creating a disbursement"
        end

        return [DisbursementService::Create.new(
          source_event_id: transfer.source_event_id, destination_event_id: transfer.event_id, name: transfer.name,
          amount: Money.from_cents(transfer.amount, "USD"), requested_by_id: requester.id, transfer_type: "transfer", skip_auto_approve: true
        ).run]
      when "approve_disbursement"
        unless target.scheduled_on.present? ? target.may_mark_scheduled? : target.may_mark_approved?
          raise ArgumentError, "Disbursement preconditions no longer hold"
        end

        target.approve_by_admin(actor)
      when "reject_ach_transfer" then target.mark_rejected!(actor)
      when "approve_ach_transfer"
        raise ArgumentError, "ACH transfer is no longer pending" unless target.pending? && target.may_mark_in_transit?

        payment = target.payment
        if payment && (payment.legal_entity.tin_banned? || payment.legal_entity.archived? || !payment.legal_entity.payable?(requires_tax_form: payment.requires_tax_form))
          raise ArgumentError, "The payment recipient is not payable"
        end

        return [target, "deferred_external_provider"] if live_provider_mode(action_name, target, parameters) == "unavailable"

        target.approve!(actor)
      when "approve_reimbursement_report"
        raise ArgumentError, "Only USD reimbursements are supported" unless target.currency == "USD"
        raise ArgumentError, "Reimbursement preconditions no longer hold" unless target.may_mark_reimbursement_approved?

        GovernanceService::Admin::Transfer::Approval.new(transfer: target, amount_cents: target.amount_to_reimburse_cents, user: actor).ensure_may_approve!
        target.mark_reimbursement_approved!(approved_by: actor)
      when "reject_reimbursement_report" then target.mark_rejected!(rejected_by: actor)
      when "freeze_card_grant"
        card = target.stripe_card
        card.lock!
        raise ArgumentError, "Card grant does not have an active card" unless target.active? && card.active?

        if DemoProvider.eligible?(card, Stripe.api_key)
          DemoProvider.change_card!(card, locking: true, actor:)
          return [target, nil, DemoProvider::SYNC]
        end
        return [target, "deferred_external_provider"] unless provider_available?(Stripe.api_key)

        card.freeze!(frozen_by: actor)
        raise ArgumentError, "Card freeze was not confirmed" unless card.frozen?
      when "unfreeze_card_grant"
        card = target.stripe_card
        card.lock!
        raise ArgumentError, "Card grant does not have a frozen card" unless target.active? && card.frozen?

        if DemoProvider.eligible?(card, Stripe.api_key)
          Authz.for(actor).authorize!(card, to: :defrost?)
          DemoProvider.change_card!(card, locking: false, actor:)
          return [target, nil, DemoProvider::SYNC]
        end
        return [target, "deferred_external_provider"] unless provider_available?(Stripe.api_key)

        Authz.for(actor).authorize!(card, to: :defrost?)
        card.defrost!(defrosted_by: actor)
        raise ArgumentError, "Card unfreeze was not confirmed" unless card.active?
      when "archive_organization", "unarchive_organization"
        target.update!(hidden_at: action_name == "archive_organization" ? (target.hidden_at || Time.current) : nil)
      when "invite_user"
        invite = invite_service(target, parameters, actor)
        invite.run!
        return [invite.model]
      when "remove_user_from_organization"
        cards = target.stripe_cards.includes(:card_grant).reject { |card| card.canceled? || card.card_grant.present? }
        return [target, "deferred_external_provider"] if cards.any? && !provider_available?(Stripe.api_key)

        target.destroy!
        target.event.organizer_position_invites.pending.where(sender: target.user).find_each(&:cancel)
        cards.each { |card| card.cancel!(canceled_by: actor) }
        target.organizer_position_deletion_requests.under_review.each { |request| request.close(actor) }
      when "send_wire"
        raise ArgumentError, "Wire is no longer pending" unless target.may_mark_approved?

        payment = target.payment
        if payment && (payment.legal_entity.tin_banned? || payment.legal_entity.archived? || !payment.legal_entity.payable?(requires_tax_form: payment.requires_tax_form))
          raise ArgumentError, "The payment recipient is not payable"
        end

        mode = provider_mode || column_provider_mode(target)
        if mode == "demo_adapter"
          GovernanceService::Admin::Transfer::Approval.new(transfer: target, amount_cents: target.usd_amount_cents, user: actor).ensure_may_approve!
          target.mark_approved
          target.save!(validate: false)
          return [target, nil, DemoProvider::SYNC]
        end
        return [target, "deferred_external_provider"] unless mode == "live"

        GovernanceService::Admin::Transfer::Approval.new(transfer: target, amount_cents: target.usd_amount_cents, user: actor).ensure_may_approve!
        target.send_wire!
      when "reject_wire"
        raise ArgumentError, "Only pending wires can be rejected here" unless target.pending? && target.may_mark_rejected?

        target.mark_rejected!
      when "reject_check_deposit"
        raise ArgumentError, "Check deposit is not awaiting manual submission" unless target.manual_submission_required? && target.column_id.nil? && target.increase_id.nil?

        target.update!(status: :rejected, rejection_reason: parameters.fetch("reason"))
      when "waive_fee", "reinstate_fee"
        fee = target.fee
        if action_name == "waive_fee"
          raise ArgumentError, "Only a revenue fee can be waived" unless fee.reason == "revenue"

          fee.update!(amount_cents_as_decimal: 0, reason: :revenue_waived)
        else
          raise ArgumentError, "Only a waived fee on an incoming transaction can be reinstated" unless fee.reason == "revenue_waived" && target.amount_cents.positive?

          fee.update!(amount_cents_as_decimal: BigDecimal(target.amount_cents.to_s) * BigDecimal(target.event.revenue_fee.to_s), reason: :revenue)
        end
      when "approve_event_application"
        target.mark_approved!
        if target.teen_led?
          party = target.contract.party(:hcb)
          party.update!(user: actor) if party.pending?
        end
      when "reject_event_application"
        target.mark_rejected!(parameters["rejection_message"], parameters["rejection_reason"])
      when "lock_user_cards"
        target.update!(card_locking_suppressed_until: nil)
        UserService::UpdateCardLocking.new(user: target).run
      when "unlock_user_cards"
        target.update!(card_locking_suppressed_until: parameters.fetch("hours", 24).hours.from_now)
        UserService::UpdateCardLocking.new(user: target).run
      when "lock_user_account"
        raise ArgumentError, "Account is already locked" if target.locked?
        return [target, "deferred_external_provider"] if target.stripe_cards.active.exists? && !provider_available?(Stripe.api_key)

        target.lock!
      when "unlock_user_account"
        raise ArgumentError, "Account is not locked" unless target.locked?

        target.unlock!
      when "update_event_public_message"
        target.update!(public_message: parameters.fetch("public_message"))
      when "unfreeze_organization"
        target.update!(financially_frozen: false)
      when "update_event_name"
        target.update!(name: parameters.fetch("name"))
      when "toggle_event_transparency"
        target.update!(is_public: parameters.fetch("is_public"))
      when "lock_card", "unlock_card"
        locking = action_name == "lock_card"
        raise ArgumentError, "Card status no longer permits this action" unless locking ? target.active? : target.frozen?

        mode = live_provider_mode(action_name, target, parameters)
        if mode == "demo_adapter"
          DemoProvider.change_card!(target, locking:, actor:)
          return [target, nil, DemoProvider::SYNC]
        end
        return [target, "deferred_external_provider"] if mode == "unavailable"

        if locking
          target.freeze!(frozen_by: actor)
        else
          target.defrost!(defrosted_by: actor)
        end
        raise ArgumentError, "Card status change was not confirmed" unless locking ? target.frozen? : target.active?
      when "cancel_check"
        target.mark_rejected!(actor)
      when "reject_disbursement"
        target.mark_rejected!(actor)
      when "approve_workspace"
        key = Credentials.fetch(:GVERIFY)
        if DemoProvider.eligible?(target, key)
          raise ArgumentError, "Workspace is no longer awaiting configuration" unless target.creating?

          target.update!(verification_key: "admin-mcp-demo")
          target.mark_configuring!
          return [target, nil, DemoProvider::SYNC]
        end
        return [target, "deferred_external_provider"] unless provider_available?(key)

        GSuite::SetVerificationKeyJob.perform_later(target.id)
        return [target, "queued"]
      when "edit_workspace"
        target.update!(max_accounts: parameters.fetch("max_accounts"))
      when "submit_check_deposit"
        raise ArgumentError, "Check deposit is not awaiting manual submission" unless target.manual_submission_required? && target.column_id.nil? && target.increase_id.nil?

        column_id = parameters.fetch("column_id")
        raise ArgumentError, "Invalid Column check ID" unless column_id.is_a?(String) && column_id.match?(/\A[a-z]+_[A-Za-z0-9]+\z/)

        mode = provider_mode || column_provider_mode(target)
        if mode == "demo_adapter"
          target.update!(column_id:, status: :submitted)
          return [target, nil, DemoProvider::SYNC]
        end
        return [target, "deferred_external_provider"] unless mode == "live"

        ColumnService.get("/transfers/checks/#{column_id}")
        target.update!(column_id:, status: :submitted)
      when "refund_donation"
        raise ArgumentError, "Only settled, unrefunded donations can be refunded" unless !target.refunded? && target.canonical_transactions.any?

        if DemoProvider.eligible?(target, Stripe.api_key)
          DemoProvider.refund!(target, amount: parameters.fetch("amount_cents"), actor:)
          return [target, nil, DemoProvider::SYNC]
        end
        return [target, "deferred_external_provider"] unless provider_available?(Stripe.api_key)

        DonationService::Refund.new(donation_id: target.id, amount: parameters.fetch("amount_cents"), refunded_by: actor).run
        target.reload
      when "void_invoice", "mark_invoice_paid"
        raise ArgumentError, "Invoice is no longer open" unless target.open_v2? && !target.manually_marked_as_paid_at?
        return [target, "deferred_external_provider"] if target.stripe_invoice_id.present? && !provider_available?(Stripe.api_key)

        marking_paid = action_name == "mark_invoice_paid"
        InvoiceService::MarkVoid.new(invoice_id: target.id, user: actor, log_void: !marking_paid).run
        target.reload
        if marking_paid
          target.update!(manually_marked_as_paid_at: Time.current, manually_marked_as_paid_user: actor, manually_marked_as_paid_reason: parameters["reason"])
          target.create_activity(key: "invoice.manually_marked_paid", owner: actor, parameters: { reason: target.manually_marked_as_paid_reason }.compact)
        end
      when "update_transfer_limit"
        amount = parameters.fetch("amount_cents")
        raise ArgumentError, "Limit must be nonnegative integer cents" unless amount.is_a?(Integer) && amount >= 0

        transfer_limit(target).update!(amount_cents: amount)
      end
      [target]
    end

    def provider_available?(key)
      (Rails.env.production? || Rails.env.development?) && key.present? && !key.match?(/fake|placeholder|\.\.\./i)
    end

    def column_provider_mode(target)
      key = Credentials.fetch(:COLUMN, ColumnService::ENVIRONMENT, :API_KEY)
      return "demo_adapter" if DemoProvider.eligible?(target, key)

      provider_available?(key) ? "live" : "unavailable"
    end

    def dashboard_provider_mode(action_name, target)
      return "demo_adapter" if DemoProvider.for_action?(action_name, target)

      key = action_name == "reissue_contract" ? Credentials.fetch(:DOCUSEAL) : Stripe.api_key
      provider_available?(key) ? "live" : "unavailable"
    end

    def live_provider_mode(action_name, target, parameters)
      return "demo_adapter" if DemoProvider.for_action?(action_name, target, parameters:)

      key = case action_name
            when "approve_ach_transfer"
              return if target&.scheduled_on.present?

              Credentials.fetch(:COLUMN, ColumnService::ENVIRONMENT, :API_KEY)
            when "send_wire", "submit_check_deposit", "approve_check", "stop_check_payment", "send_real_time_ach", "reverse_reimbursement_payout"
              Credentials.fetch(:COLUMN, ColumnService::ENVIRONMENT, :API_KEY)
            when "approve_workspace", "verify_workspace"
              Credentials.fetch(:GVERIFY)
            when "reissue_contract"
              Credentials.fetch(:DOCUSEAL)
            when "issue_standalone_card", "activate_standalone_card", "lock_card", "unlock_card", "freeze_card_grant",
                 "unfreeze_card_grant", "refund_donation", "create_invoice", "cancel_recurring_donation", "activate_card_grant"
              Stripe.api_key
            when "cancel_card_grant", "cancel_card"
              return unless target.is_a?(StripeCard) || target&.stripe_card

              Stripe.api_key
            when "lock_user_account"
              return unless target&.stripe_cards&.active&.exists?

              Stripe.api_key
            when "remove_user_from_organization"
              return unless target&.stripe_cards&.any? { |card| !card.canceled? && card.card_grant.nil? }

              Stripe.api_key
            when "void_invoice", "mark_invoice_paid"
              return if target&.stripe_invoice_id.blank?

              Stripe.api_key
            else return
            end
      provider_available?(key) ? "live" : "unavailable"
    end

    def audit_details(action_name, result, parameters, reviewed)
      recipient = case action_name
                  when "resend_invitation" then result.user.email
                  when "resend_contract" then result.parties.find(parameters.fetch("party_id")).email
                  when "reissue_contract" then result.parties.not_hcb.order(:id).map { |party| "#{party.role.humanize}: #{party.email}" }.join(", ")
                  end
      return { "audit_recipient" => recipient } if recipient.present?

      amount, recipient, currency = case result
                                    when CheckDeposit then [result.amount_cents, result.event.name]
                                    when Disbursement then [result.amount, result.event.name]
                                    when AchTransfer, Check, IncreaseCheck then [result.amount, result.recipient_name]
                                    when Wire then [result.usd_amount_cents, result.recipient_name]
                                    when WiseTransfer then [result.usd_amount_cents_or_quoted, result.recipient_name]
                                    when PaypalTransfer then [result.amount_cents, result.recipient_name]
                                    when CardGrant then [result.amount_cents, result.user&.name || result.email]
                                    when Invoice then [result.total || result.item_amount, result.sponsor.name]
                                    when Donation, RecurringDonation then [result.amount, parameters["resend_receipt"] ? result.email : result.name]
                                    when Payment then [result.amount_cents, result.payee.display_name, result.currency]
                                    when Fee then [result.amount_cents_as_decimal.to_i, result.event.name]
                                    when Reimbursement::Expense then [result.amount_cents, result.report.user.name, result.report.currency]
                                    when Reimbursement::Report then [result.amount_to_reimburse_cents, result.user.name, result.currency]
                                    end
      amount = if action_name == "update_wise_transfer"
                 parameters["usd_amount_cents"] || amount
               elsif action_name == "move_reimbursement_expense"
                 amount
               elsif action_name.in?(%w[refund_invoice refund_donation top_up_card_grant withdraw_card_grant])
                 parameters.fetch("amount_cents")
               else
                 reviewed["amount_cents"] || amount
               end
      return {} unless amount

      currency = "USD" if action_name == "update_wise_transfer" && parameters["usd_amount_cents"]
      { "audit_amount_cents" => amount, "audit_recipient" => recipient || reviewed["recipient"] || reviewed["source"],
        "audit_currency" => currency || reviewed["currency"] || "USD",
      }
    end

    def expense_destination(parameters)
      Reimbursement::Report.find(parameters.fetch("report_id"))
    end

    def dashboard_record(action_name, event, parameters, actor)
      if action_name == "create_card_grant"
        event.card_grants.build(**parameters.except("amount_cents").symbolize_keys, amount_cents: positive_cents!(parameters), sent_by: actor)
      else
        recipient = check_recipient(event, parameters)
        event.increase_checks.build(memo: parameters.fetch("memo"), payment_for: parameters.fetch("payment_for"),
                                    amount: positive_cents!(parameters), user: actor, payment_recipient: recipient)
      end
    end

    def check_recipient(event, parameters)
      id = parameters.fetch("payment_recipient_id")
      recipient = if id.is_a?(Integer)
                    event.payment_recipients.find(id)
                  elsif id.is_a?(String)
                    event.payment_recipients.find_by_hashid!(id)
                  else
                    raise ArgumentError, "A payment recipient ID is required"
                  end
      raise ArgumentError, "Recipient must have check payment details" unless recipient.payment_model == "IncreaseCheck"

      recipient
    end

    def positive_cents!(parameters)
      amount = parameters.fetch("amount_cents", nil)
      raise ArgumentError, "Amount must be positive integer cents" unless amount.is_a?(Integer) && amount.positive?

      amount
    end

    def dashboard_facts(action_name, target, parameters)
      if action_name == "create_raw_transaction"
        bank = parameters.fetch("unique_bank_identifier")
        amount = parameters.fetch("amount_cents")
        date = Date.iso8601(parameters.fetch("date"))
        memo = parameters.fetch("memo")
        unless bank.is_a?(String) && bank.present? && HashedTransaction.exists?(unique_bank_identifier: bank) &&
               amount.is_a?(Integer) && !amount.zero? && amount.between?(-2**31, (2**31) - 1) && memo.is_a?(String) && memo.present?
          raise ArgumentError, "Provide a known bank identifier, date, signed amount and memo"
        end

        return { "record" => "Manual transaction for #{bank} on #{date.iso8601}", "amount_cents" => amount }
      end

      if action_name == "bulk_verify_workspaces"
        workspaces = eligible_workspaces_for_verification
        return { "record" => "Eligible workspaces awaiting verification", "workspace_count" => workspaces.size,
                 "workspace_ids" => workspaces.map(&:first), "workspace_domains" => workspaces.map(&:last)
}
      end

      if action_name.in?(%w[create_event_group create_referral_program])
        raise ArgumentError, "Name is required" unless parameters["name"].is_a?(String) && parameters["name"].present?

        return { "record" => parameters.fetch("name") }
      end

      facts = dashboard_state(action_name, target, parameters).merge("record_version" => target.updated_at&.iso8601(6))
      facts["source"] = target.is_a?(Event) ? target.name : target.try(:event)&.name
      facts["record"] = "#{target.class.name} ##{target.id}"
      facts["recipient"] = target.try(:recipient_name) || target.try(:name) || target.try(:user)&.name
      facts["provider_mode"] = dashboard_provider_mode(action_name, target) if action_name.in?(REVIEWED_PROVIDER_ACTIONS)
      case action_name
      when "update_donation_donor"
        raise ArgumentError, "Edit recurring donors on the HCB dashboard" if target.recurring_donation_id?
        raise ArgumentError, "Provide donor changes or request a receipt resend" if parameters.except("resend_receipt").empty? && parameters["resend_receipt"] != true
        unless parameters.slice("name", "email").values.all?(String) &&
               parameters.slice("anonymous", "resend_receipt").values.all? { |value| [true, false].include?(value) }
          raise ArgumentError, "Provide text donor details and boolean anonymity and receipt settings"
        end
        if parameters["resend_receipt"] &&
           (!(target.in_transit? || target.deposited?) || parameters.fetch("email", target.email).blank?)
          raise ArgumentError, "A receipt can only be resent for an eligible donation with a recipient email"
        end

        facts["recipient"] = parameters.fetch("email", target.email).strip.downcase if parameters["resend_receipt"]
      when "move_reimbursement_expense"
        report = expense_destination(parameters)
        raise ArgumentError, "Choose a different draft report" if !report.draft? || report.locked? || report == target.report

        facts.merge!("destination_report_id" => report.id, "destination_status" => report.aasm_state,
                     "destination_version" => report.updated_at.iso8601(6), "recipient" => report.user.name,
                     "destination_organization" => report.event&.name, "destination_currency" => report.currency,
                     "source" => target.report.event&.name)
      when "update_document", "update_event_application"
        raise ArgumentError, "Provide at least one text field" if parameters.empty? || !parameters.values.all?(String)
        if action_name == "update_document" && parameters.key?("category") && !Document.categories.key?(parameters["category"])
          raise ArgumentError, "Choose a valid document category"
        end
      when "archive_document", "unarchive_document", "archive_event_application", "unarchive_event_application"
        raise ArgumentError, "Record is already in the requested archive state" if target.archived? == action_name.start_with?("archive_")
      when "create_organization_tag", "update_organization_tag"
        raise ArgumentError, "Provide tag attributes as text" if parameters.empty? || !parameters.values.all?(String)

        tag = target.is_a?(Tag) ? Tag.find(target.id) : Tag.new(event: target)
        tag.assign_attributes(parameters)
        tag.label = tag.label&.strip
        raise ActiveRecord::RecordInvalid, tag unless tag.valid?
      when "charge_standalone_fee"
        raise ArgumentError, "Provide a fee memo" unless parameters["memo"].is_a?(String) && parameters["memo"].present?

        facts["amount_cents"] = positive_cents!(parameters)
      when "reissue_contract"
        messages = parameters.fetch("reissue_messages")
        unless target.may_mark_voided? && target.contractable.respond_to?(:send_contract) && messages.is_a?(Hash) &&
               (messages.keys - target.parties.not_hcb.pluck(:role)).empty? && messages.values.all?(String) && messages.values.any?(&:present?)
          raise ArgumentError, "Provide a message for at least one party on a contract that can be reissued"
        end
      when "issue_standalone_card"
        raise ArgumentError, "The organization cannot issue cards" if target.unapproved? || target.financially_frozen?
      when "activate_standalone_card"
        if target.virtual? || target.subledger_id? || target.card_grant || target.initially_activated? || target.replacement_for_id?
          raise ArgumentError, "Only new standalone physical cards that are not replacements can be activated here"
        end
      when "approve_organization"
        raise ArgumentError, "Organization is not awaiting approval" unless target.may_mark_approved?
      when "fulfill_disbursement"
        raise ArgumentError, "Fulfill repayment splits on the HCB dashboard" if target.repayment_split_id?
      when "set_ach_speed"
        raise ArgumentError, "same_day must be a boolean" unless [true, false].include?(parameters["same_day"])
        raise ArgumentError, "Only pending ACH transfers can change speed" unless target.pending?
      when "set_running_balance", "set_workspace_immunity"
        field = action_name == "set_running_balance" ? "running_balance_enabled" : "immune_to_revocation"
        raise ArgumentError, "#{field} must be a boolean" unless [true, false].include?(parameters[field])
        raise ArgumentError, "Only auditors can use running balances" if action_name == "set_running_balance" && !target.auditor?
      when "assign_canonical_transaction"
        destination = Event.find(parameters.fetch("event_id"))
        facts.merge!("recipient" => destination.name, "destination_event_id" => destination.id)
      when "create_invoice"
        sponsor = target.sponsors.find(parameters.fetch("sponsor_id"))
        date = Date.iso8601(parameters.fetch("due_date"))
        raise ArgumentError, "Invoice due date must be in the future" unless date > Date.current

        facts.merge!("recipient" => sponsor.name, "amount_cents" => positive_cents!(parameters), "sponsor_version" => sponsor.updated_at.iso8601(6),
                     "demo_adapter" => DemoProvider.for_action?(action_name, target, parameters:))
      when "update_event_settings"
        raise ArgumentError, "Supply at least one setting" if parameters.empty?
        if parameters.key?("plan") && Event::Plan.available_plans.none? { |plan| plan.name == parameters["plan"] }
          raise ArgumentError, "Invalid organization plan"
        end
        if parameters.key?("wire_minimum_exempt") && ![true, false].include?(parameters["wire_minimum_exempt"])
          raise ArgumentError, "Wire minimum exemption must be a boolean"
        end

        if parameters.key?("custom_fee_cents") || parameters.key?("custom_fee_memo")
          amount = parameters["custom_fee_cents"]
          memo = parameters["custom_fee_memo"]
          raise ArgumentError, "Supply a positive fee in cents and a memo" unless amount.is_a?(Integer) && amount >= 100 && memo.is_a?(String) && memo.present?
        end
      when "update_card_controls"
        raise ArgumentError, "Cash withdrawal control must be a boolean" unless [true, false].include?(parameters["cash_withdrawal_enabled"])
      when "activate_event_application"
        raise ArgumentError, "Invalid risk level" unless Event.risk_levels.key?(parameters["risk_level"])
        raise ArgumentError, "Only an approved application with a signed contract can be activated" unless target.approved? && target.contract&.signed? && target.event.nil?

        facts["demo_adapter"] = DemoProvider.for_action?(action_name, target)
      when "update_wire", "update_wise_transfer"
        raise ArgumentError, "Supply transfer remarks" if parameters.empty?
        raise ArgumentError, "Transfer remarks must be text" unless parameters.except("usd_amount_cents").values.all?(String)

        if parameters.key?("usd_amount_cents")
          amount = parameters.fetch("usd_amount_cents")
          raise ArgumentError, "USD amount must be a positive integer number of cents" unless amount.is_a?(Integer) && amount.positive?

          facts["proposed_usd_amount_cents"] = amount
        end
      when "replace_event_groups"
        ids = positive_ids!(parameters.fetch("event_group_ids"))
        raise ArgumentError, "Unknown event group" unless Event::Group.where(id: ids).count == ids.size
        if parameters.key?("new_event_group_name") && (!parameters["new_event_group_name"].is_a?(String) || parameters["new_event_group_name"].blank?)
          raise ArgumentError, "New group name must be nonblank text"
        end

        facts["proposed_group_ids"] = ids
        facts["new_event_group_name"] = parameters["new_event_group_name"]
      when "bulk_map_canonical_transactions"
        transactions = bulk_mapping_records(parameters)
        facts["transactions"] = transactions.map { |record| canonical_mapping_state(record).merge("id" => record.id, "version" => record.updated_at.iso8601(6)) }
      when "unmap_canonical_transaction"
        raise ArgumentError, "The transaction has no organization mapping" unless target.canonical_event_mapping || target.ledger_item&.primary_ledger
      when "create_ledger_audit_task"
        raise ArgumentError, "Ledger item has no HCB code" unless target.hcb_code
        raise ArgumentError, "Ledger item is already flagged" if facts["flagged_task_id"]
      when "link_wise_to_canonical_transaction"
        wise = WiseTransfer.find(parameters.fetch("wise_transfer_id"))
        pending = wise.canonical_pending_transaction
        unless wise.sent? && wise.usd_amount_cents.present? && -wise.usd_amount_cents == target.amount_cents &&
               pending&.ledger_item && !pending.canonical_pending_settled_mappings.exists? && !target.canonical_pending_settled_mapping
          raise ArgumentError, "Choose an unsettled sent Wise transfer matching the transaction amount"
        end

        facts.merge!("wise_transfer_id" => wise.id, "wise_pending_transaction_id" => pending.id,
                     "destination_event_id" => wise.event_id, "recipient" => wise.event.name, "wise_version" => wise.updated_at.iso8601(6))
      when "update_disbursement_category"
        disbursement_categories(target, parameters)
      when "reverse_ach_transfer"
        raise ArgumentError, "Only deposited standard ACH transfers can be reversed" unless target.may_reverse?
        raise ArgumentError, "Select a valid reversal reason" unless AchTransfer::REVERSAL_REASONS.key?(parameters["reason"])
        raise ArgumentError, "Description must be text" if parameters.key?("description") && !parameters["description"].is_a?(String)

        facts["demo_adapter"] = DemoProvider.for_action?(action_name, target)
      when "create_sponsor", "update_sponsor", "delete_sponsor"
        if action_name == "delete_sponsor"
          raise ArgumentError, "Delete sponsors with invoices on the HCB dashboard" if target.invoices.exists?
        else
          raise ArgumentError, "Supply sponsor details" if parameters.empty?
          raise ArgumentError, "Sponsor details must be text" unless parameters.values.all?(String)
        end
        facts["demo_adapter"] = DemoProvider.for_action?(action_name, target, parameters:)
      when "refund_invoice"
        if !target.paid_v2? || target.stripe_charge_id.blank? || target.canonical_transactions.none?
          raise ArgumentError, "Only a settled invoice with an unrefunded Stripe charge can be refunded"
        end

        amount = positive_cents!(parameters)
        raise ArgumentError, "Refund exceeds the invoice total" if amount > target.total.to_i

        facts.merge!("amount_cents" => amount, "invoice_total_cents" => target.total, "demo_adapter" => DemoProvider.for_action?(action_name, target))
      when "approve_wise_transfer"
        facts["amount_cents"] = target.quoted_usd_amount_cents
      when "reject_wise_transfer", "reject_paypal_transfer"
        if target.is_a?(WiseTransfer) && target.usd_amount_cents_or_quoted
          facts["amount_cents"] = target.usd_amount_cents_or_quoted
        else
          facts["amount_cents"] = target.amount_cents
          facts["currency"] = target.currency if target.is_a?(WiseTransfer)
        end
      when "revoke_workspace"
        raise ArgumentError, "Revocation reason is required" if !parameters["reason"].is_a?(String) || parameters["reason"].blank?
      when "create_card_grant", "create_check", "top_up_card_grant", "withdraw_card_grant", "send_wise_transfer"
        facts["amount_cents"] = positive_cents!(parameters)
        facts["recipient"] = parameters["email"] || facts["recipient"]
        if action_name == "create_check"
          recipient = check_recipient(target, parameters)
          facts.merge!("recipient" => recipient.name, "recipient_id" => recipient.id, "recipient_version" => recipient.updated_at.iso8601(6))
        end
        if action_name == "send_wise_transfer"
          raise ArgumentError, "wise_id must be a numeric reference" unless parameters["wise_id"].is_a?(String) && parameters["wise_id"].match?(/\A\d+\z/)
          raise ArgumentError, "wise_recipient_id must be a Wise recipient reference" unless parameters["wise_recipient_id"].is_a?(String) && parameters["wise_recipient_id"].match?(/\A[\h-]{36}\z/)

          facts["record"] = "#{facts['record']} (Wise transfer ##{parameters['wise_id']})"
        end
      when "override_phone_verification", "send_paypal_transfer"
        key = action_name == "override_phone_verification" ? "bypassed" : "confirmed_manually_sent"
        raise ArgumentError, "#{key} must be a boolean" unless [true, false].include?(parameters[key])
        if action_name == "send_paypal_transfer" && !parameters[key]
          raise ArgumentError, "Confirm the PayPal payment before recording its approval"
        end

        facts["record"] = "#{facts['record']} (#{key.humanize}: #{parameters[key]})"
        facts["amount_cents"] = target.amount_cents if action_name == "send_paypal_transfer"
      when "approve_check", "stop_check_payment", "send_real_time_ach"
        facts["amount_cents"] = target.amount
      when "retry_reimbursement_payout", "reverse_reimbursement_payout"
        facts["amount_cents"] = target.payout_holding&.amount_cents&.abs
        facts["payout_method_id"] = target.payout_method&.id
      end
      facts
    end

    def positive_ids!(ids)
      unless ids.is_a?(Array) && ids.all? { |id| id.is_a?(Integer) && id.positive? } && ids.uniq.size == ids.size
        raise ArgumentError, "Expected an array of distinct positive IDs"
      end

      ids.sort
    end

    def bulk_mapping_records(parameters, lock: false)
      ids = positive_ids!(parameters.fetch("transaction_ids"))
      raise ArgumentError, "Select 1–20 transactions" unless ids.size.between?(1, 20)

      relation = CanonicalTransaction.where(id: ids).order(:id)
      relation = relation.lock if lock
      records = relation.to_a
      raise ActiveRecord::RecordNotFound unless records.size == ids.size

      records
    end

    def canonical_mapping_state(record)
      { "amount_cents" => record.amount_cents, "organization_id" => record.canonical_event_mapping&.event_id,
        "primary_ledger_id" => record.ledger_item&.primary_ledger&.id, "wise_transfer_id" => (record.transaction_source_id if record.transaction_source_type == "WiseTransfer")
}
    end

    def map_canonical_transaction!(record, event, actor)
      mapped = CanonicalTransactionService::SetEvent.new(canonical_transaction_id: record.id, event_id: event&.id, user: actor).run
      ledger = Ledger.find_or_create_by!(primary: true, event:) if event
      Ledger::Mapping.map_primary!(ledger:, ledger_item: mapped.ledger_item, mapped_by: actor)
      mapped.reload
    end

    def link_wise_to_canonical_transaction!(record, wise_transfer_id, actor)
      wise = WiseTransfer.find(wise_transfer_id)
      pending = wise.canonical_pending_transaction
      pending.lock!
      raise ArgumentError, "The Wise transfer is already settled" if pending.canonical_pending_settled_mappings.exists?

      mapped = CanonicalTransactionService::SetEvent.new(canonical_transaction_id: record.id, event_id: wise.event_id, user: actor).run
      ledger = Ledger.find_or_create_by!(primary: true, event: wise.event)
      Ledger::Mapping.map_primary!(ledger:, ledger_item: pending.ledger_item, mapped_by: actor)
      CanonicalPendingTransactionService::Settle.new(canonical_transaction: mapped, canonical_pending_transaction: pending).run!
      mapped.update!(hcb_code: wise.hcb_code, transaction_source: wise)
      wise.mark_deposited!
      mapped.reload
    end

    def update_wise_transfer!(transfer, parameters, actor)
      transfer.assign_attributes(parameters)
      if transfer.usd_amount_cents_changed? && transfer.usd_amount_cents > transfer.approval_attempts.approved.maximum(:attempted_amount_cents).to_i
        unless transfer.valid?
          raise ActiveRecord::RecordInvalid, transfer
        end

        GovernanceService::Admin::Transfer::Approval.new(transfer:, amount_cents: transfer.usd_amount_cents, user: actor).ensure_may_approve!
      end
      transfer.save!
    end

    def eligible_workspaces_for_verification
      workspaces = GSuite.verifying.order(:id)
      return workspaces.pluck(:id, :domain) if provider_available?(Credentials.fetch(:GVERIFY))

      workspaces.includes(:event).filter_map do |workspace|
        [workspace.id, workspace.domain] if DemoProvider.for_action?("verify_workspace", workspace)
      end
    end

    def dashboard_state(action_name, target, parameters = {})
      case action_name
      when "update_donation_donor"
        {
          "name" => target.name(show_anonymous: true), "anonymous" => target.anonymous?, "status" => target.aasm_state,
          "receipt_resendable" => target.receipt_resendable?, "amount_cents" => target.amount
        }
      when "move_reimbursement_expense"
        {
          "report_id" => target.reimbursement_report_id, "status" => target.aasm_state, "amount_cents" => target.amount_cents,
          "currency" => target.report.currency, "approved_by_id" => target.approved_by_id, "source_report_status" => target.report.aasm_state
        }
      when "update_document", "archive_document", "unarchive_document", "delete_document"
        { "name" => target.name, "category" => target.category, "archived" => target.archived?, "deleted" => target.deleted? }
      when "update_event_application", "archive_event_application", "unarchive_event_application"
        target.attributes.slice(*parameters.keys).merge("archived" => target.archived?, "status" => target.aasm_state,
                                                        "contract_id" => target.contract&.id, "contract_status" => target.contract&.aasm_state)
      when "create_organization_tag", "update_organization_tag", "delete_organization_tag"
        if target.is_a?(Tag)
          target.attributes.slice("label", "color", "emoji").merge("tagged_transactions" => target.ledger_items.count, "deleted" => target.destroyed?)
        else
          { "existing_tags" => target.tags.count }
        end
      when "charge_standalone_fee"
        if target.is_a?(Fee)
          { "amount_cents" => target.amount_cents_as_decimal.to_i, "memo" => target.memo, "organization_id" => target.event_id }
        else
          { "organization_id" => target.id, "sponsorship_fee_rate" => target.revenue_fee.to_s }
        end
      when "create_raw_transaction"
        target ? { "bank_identifier" => target.unique_bank_identifier, "date" => target.date_posted.iso8601, "amount_cents" => target.amount_cents } : {}
      when "reissue_contract"
        { "status" => target.aasm_state, "reissue_of_id" => target.reissue_of_id, "party_roles" => target.parties.order(:id).pluck(:role) }
      when "issue_standalone_card"
        if target.is_a?(StripeCard)
          { "card_type" => target.card_type, "cardholder_id" => target.stripe_cardholder_id, "status" => target.stripe_status }
        else
          { "card_type" => "virtual", "organization_status" => target.aasm_state, "financially_frozen" => target.financially_frozen? }
        end
      when "activate_standalone_card"
        { "card_type" => target.card_type, "status" => target.stripe_status, "initially_activated" => target.initially_activated? }
      when "bulk_verify_workspaces" then {}
      when "create_event_group", "delete_event_group"
        target ? { "name" => target.name, "organization_ids" => target.memberships.order(:event_id).pluck(:event_id), "deleted" => target.destroyed? } : {}
      when "create_referral_program"
        target ? { "name" => target.name, "redirect_to" => target.redirect_to } : {}
      when "create_referral_link"
        target.is_a?(Referral::Link) ? { "name" => target.name, "slug" => target.slug } : { "program_name" => target.name, "links_count" => target.links.count }
      when "update_wire", "update_wise_transfer"
        state = { "status" => target.aasm_state, "amount_cents" => target.amount_cents, "currency" => target.currency, "payment_for" => target.payment_for }
        state["memo"] = target.memo if action_name == "update_wire"
        state["usd_amount_cents"] = target.usd_amount_cents if action_name == "update_wise_transfer"
        state
      when "replace_event_groups"
        { "group_ids" => Event::GroupMembership.where(event: target).order(:event_group_id).pluck(:event_group_id) }
      when "bulk_map_canonical_transactions"
        { "transaction_mappings" => bulk_mapping_records(parameters).to_h { |record| [record.id.to_s, record.canonical_event_mapping&.event_id] } }
      when "unmap_canonical_transaction", "link_wise_to_canonical_transaction"
        canonical_mapping_state(target)
      when "mark_ledger_audit_reviewed", "flag_ledger_audit_task"
        { "status" => target.status, "reviewer_id" => target.reviewer_id, "ledger_item_id" => target.ledger_item_id, "audit_id" => target.admin_ledger_audit_id }
      when "create_ledger_audit_task"
        if target.is_a?(Admin::LedgerAudit::Task)
          { "task_id" => target.id, "status" => target.status }
        else
          { "flagged_task_id" => Admin::LedgerAudit::Task.find_by(hcb_code: target.hcb_code, status: "flagged")&.id }
        end
      when "update_disbursement_category"
        { "status" => target.aasm_state, "source_category" => target.source_transaction_category&.slug, "destination_category" => target.destination_transaction_category&.slug }
      when "set_running_balance" then { "running_balance_enabled" => target.running_balance_enabled? }
      when "claim_point_of_contact" then { "point_of_contact_id" => target.point_of_contact_id }
      when "toggle_fee_waiver_eligibility" then { "fee_waiver_eligible" => target.fee_waiver_eligible? }
      when "set_ach_speed" then { "status" => target.aasm_state, "same_day" => target.same_day? }
      when "reverse_ach_transfer" then { "status" => target.aasm_state, "amount_cents" => target.amount, "reversed" => target.reversed? }
      when "set_workspace_immunity"
        { "immune_to_revocation" => target.immune_to_revocation?, "revocation_id" => target.revocation&.id, "revocation_status" => target.revocation&.aasm_state }
      when "assign_organizer_removal", "unassign_organizer_removal", "close_organizer_removal", "reopen_organizer_removal"
        { "status" => target.status.to_s, "closed_at" => target.closed_at&.iso8601, "assignee_id" => target.assignee_id }
      when "cancel_workspace_revocation"
        { "revocation_id" => target.revocation&.id, "revocation_status" => target.revocation&.aasm_state, "scheduled_at" => target.revocation&.scheduled_at&.iso8601 }
      when "make_card_design_common", "make_card_design_unlisted"
        { "common" => target.common?, "organization_id" => target.event_id, "provider_status" => target.stripe_status }
      when "assign_canonical_transaction"
        { "organization_id" => target.canonical_event_mapping&.event_id, "primary_ledger_id" => target.ledger_item&.primary_ledger&.id }
      when "create_invoice" then target.is_a?(Invoice) ? { "status" => target.status } : {}
      when "create_sponsor", "update_sponsor", "delete_sponsor"
        target.is_a?(Sponsor) ? { "name" => target.name, "invoices_count" => target.invoices.count, "deleted" => target.destroyed? } : {}
      when "refund_invoice"
        { "status" => target.aasm_state, "amount_cents" => target.total, "settled" => target.canonical_transactions.exists? }
      when "add_event_to_group", "remove_event_from_group"
        group = Event::Group.find(parameters.fetch("event_group_id"))
        { "group" => group.name, "group_member" => group.memberships.exists?(event: target) }
      when "update_event_settings"
        target.attributes.slice(*parameters.keys).merge(
          "plan" => target.plan&.type, "wire_minimum_exempt" => Flipper.enabled?(:exempt_from_wire_minimum, target),
          "minimum_wire_amount_cents" => target.minimum_wire_amount_cents
        )
      when "update_card_controls"
        { "card_status" => target.stripe_status, "cash_withdrawal_enabled" => target.cash_withdrawal_enabled? }
      when "cancel_recurring_donation"
        { "status" => target.stripe_status, "cancelled_at" => target.canceled_at&.iso8601, "amount_cents" => target.amount }
      when "activate_event_application"
        { "status" => target.aasm_state, "contract_status" => target.contract&.aasm_state, "organization_id" => target.event&.id }
      when "freeze_organization" then { "financially_frozen" => target.financially_frozen? }
      when "delete_demo_organization" then { "demo_mode" => target.demo_mode?, "deleted" => target.deleted? }
      when "resend_contract"
        party = target.parties.find(parameters.fetch("party_id"))
        { "status" => target.aasm_state, "party_role" => party.role, "party_status" => party.aasm_state }
      when "revoke_workspace" then { "status" => target.aasm_state, "revocation_status" => target.revocation&.aasm_state }
      when "archive_invoice", "unarchive_invoice" then { "archived" => target.archived_at.present? }
      when "cancel_invitation", "resend_invitation" then { "pending" => invitation_pending?(target), "cancelled" => target.cancelled? }
      when "create_card_grant", "create_check"
        target.is_a?(Event) ? {} : { "status" => target.try(:status) || target.aasm_state }
      when "activate_card_grant", "cancel_card_grant", "top_up_card_grant", "withdraw_card_grant"
        { "status" => target.status, "amount_cents" => target.amount_cents, "card_id" => target.stripe_card_id, "card_status" => target.stripe_card&.stripe_status }
      when "cancel_card"
        { "card_status" => target.stripe_status, "grant_status" => target.card_grant&.status }
      when "override_phone_verification"
        { "bypassed" => target.phone_number_verification_bypassed? }
      when "retry_reimbursement_payout", "reverse_reimbursement_payout"
        { "status" => target.aasm_state, "payout_status" => target.payout_holding&.reload&.aasm_state }
      when "approve_check", "stop_check_payment"
        { "status" => target.aasm_state, "provider_status" => target.column_status }
      else
        { "status" => target.aasm_state }
      end
    end

    def perform_dashboard!(action_name, target, parameters, actor, user_session:, provider_mode: nil)
      column_key = Credentials.fetch(:COLUMN, ColumnService::ENVIRONMENT, :API_KEY)
      case action_name
      when "update_donation_donor"
        edits = parameters.except("resend_receipt")
        raise ActiveRecord::RecordInvalid, target unless edits.empty? || target.update_donor_details(edits)

        if parameters["resend_receipt"]
          raise ArgumentError, "The donation cannot resend its receipt" unless target.receipt_resendable?

          target.send_receipt!
          return [target, nil, { "delivery_status" => "queued" }]
        end
        return [target]
      when "move_reimbursement_expense"
        target.update!(report: expense_destination(parameters), expense_number: nil, aasm_state: :pending, approved_by_id: nil)
        return [target]
      when "update_document", "update_event_application"
        target.update!(parameters)
        return [target]
      when "archive_document"
        target.mark_archive!(actor)
        return [target]
      when "unarchive_document"
        target.mark_unarchive!
        return [target]
      when "delete_document"
        target.destroy!
        return [target]
      when "archive_event_application"
        target.archive!
        return [target]
      when "unarchive_event_application"
        target.unarchive!
        return [target]
      when "create_organization_tag", "update_organization_tag"
        tag = target.is_a?(Tag) ? target : target.tags.build
        tag.assign_attributes(parameters)
        tag.label = tag.label&.strip
        tag.save!
        return [tag]
      when "delete_organization_tag"
        target.destroy!
        return [target]
      when "charge_standalone_fee"
        return [target.fees.create!(memo: parameters.fetch("memo"), amount_cents_as_decimal: parameters.fetch("amount_cents"),
                                    event_sponsorship_fee: target.revenue_fee, reason: :manual)]
      when "create_raw_transaction"
        return [RawCsvTransactionService::Create.new(
          unique_bank_identifier: parameters.fetch("unique_bank_identifier"), date: parameters.fetch("date"),
          memo: parameters.fetch("memo"), amount: Money.from_cents(parameters.fetch("amount_cents"), "USD").to_d
        ).run]
      when "reissue_contract"
        mode = provider_mode || dashboard_provider_mode(action_name, target)
        if mode == "demo_adapter"
          replacement = DemoProvider.reissue_contract!(target, messages: parameters.fetch("reissue_messages"))
          return [replacement, nil, DemoProvider::SYNC.merge("delivery_status" => "queued")]
        end
        return [target, "deferred_external_provider"] unless mode == "live"

        target.mark_voided!(reissuing: true)
        replacement = target.contractable.send_contract(
          cosigner_email: target.party(:cosigner)&.email, include_videos: target.include_videos,
          reissue_messages: parameters.fetch("reissue_messages"), reissue_of: target
        )
        return [replacement, nil, { "delivery_status" => "queued" }]
      when "issue_standalone_card"
        mode = provider_mode || dashboard_provider_mode(action_name, target)
        return [DemoProvider.issue_standalone_card!(target, actor:), nil, DemoProvider::SYNC] if mode == "demo_adapter"
        return [target, "deferred_external_provider"] unless mode == "live"

        unless actor.stripe_cardholder&.stripe_id.present? && actor.birthday.present? && actor.phone_number_verified_or_bypassed?
          raise ArgumentError, "Set up the cardholder, birthday and verified phone in the dashboard first"
        end

        return [StripeCardService::Create.new(current_user: actor, ip_address: user_session&.ip, event_id: target.id, card_type: "virtual").run]
      when "activate_standalone_card"
        mode = provider_mode || dashboard_provider_mode(action_name, target)
        if mode == "demo_adapter"
          DemoProvider.activate_standalone_card!(target)
          return [target, nil, DemoProvider::SYNC]
        end
        return [target, "deferred_external_provider"] unless mode == "live"

        target.update!(initially_activated: true)
        target.defrost!(log_activity: false)
      when "create_event_group"
        return [actor.event_groups.create!(name: parameters.fetch("name"))]
      when "delete_event_group" then target.destroy!
      when "create_referral_program", "create_referral_link"
        record = referral_record(action_name, target, parameters, actor)
        record.save!
        return [record]
      when "update_wire" then target.update!(parameters)
      when "update_wise_transfer" then update_wise_transfer!(target, parameters, actor)
      when "replace_event_groups"
        groups = Event::Group.where(id: parameters.fetch("event_group_ids", [])).order(:id).lock.to_a
        raise ArgumentError, "Unknown event group" unless groups.size == parameters.fetch("event_group_ids", []).size

        if parameters["new_event_group_name"]
          groups << Event::Group.find_or_create_by!(user: actor, name: parameters["new_event_group_name"])
        end
        memberships = Event::GroupMembership.where(event: target)
        memberships.where.not(event_group_id: groups.map(&:id)).destroy_all
        groups.each { |group| memberships.find_or_create_by!(group:) }
      when "bulk_map_canonical_transactions"
        bulk_mapping_records(parameters).each { |record| map_canonical_transaction!(record, target, actor) }
      when "unmap_canonical_transaction"
        return [map_canonical_transaction!(target, nil, actor)]
      when "link_wise_to_canonical_transaction"
        return [link_wise_to_canonical_transaction!(target, parameters.fetch("wise_transfer_id"), actor)]
      when "mark_ledger_audit_reviewed", "flag_ledger_audit_task"
        target.update!(status: action_name == "mark_ledger_audit_reviewed" ? "reviewed" : "flagged", reviewer: actor)
      when "create_ledger_audit_task"
        code = target.hcb_code || raise(ArgumentError, "Ledger item has no HCB code")
        code.lock!
        raise ArgumentError, "Ledger item is already flagged" if Admin::LedgerAudit::Task.exists?(hcb_code: code, status: "flagged")

        return [Admin::LedgerAudit::Task.create!(hcb_code: code, ledger_item: target, status: "flagged", reviewer: actor)]
      when "update_disbursement_category" then target.update!(disbursement_categories(target, parameters))
      when "reverse_ach_transfer"
        reason = parameters.fetch("reason")
        if DemoProvider.for_action?(action_name, target)
          DemoProvider.reverse_ach!(target, reason:, actor:)
          return [target, nil, DemoProvider::SYNC]
        end
        raise ArgumentError, "Column credentials are required to reverse this ACH" unless provider_available?(column_key)

        target.reverse!(reason, description: parameters["description"], processed_by: actor)
      when "create_sponsor", "update_sponsor", "delete_sponsor"
        demo = DemoProvider.for_action?(action_name, target, parameters:)
        raise ArgumentError, "Stripe credentials are required to change this sponsor" unless demo || provider_available?(Stripe.api_key)

        sponsor = action_name == "create_sponsor" ? Sponsor.new(event: target) : target
        sponsor.skip_stripe_sync = demo
        if action_name == "delete_sponsor"
          sponsor.destroy!
        else
          sponsor.update!(parameters)
        end
        return [sponsor, nil, (DemoProvider::SYNC if demo)]
      when "refund_invoice"
        amount = positive_cents!(parameters)
        if DemoProvider.for_action?(action_name, target)
          target.canonical_pending_transactions.update_all(fronted: false)
          target.mark_refunded!(actor, amount)
          return [target, nil, DemoProvider::SYNC]
        end
        raise ArgumentError, "Stripe credentials are required to refund this invoice" unless provider_available?(Stripe.api_key)

        InvoiceService::Refund.new(invoice_id: target.id, amount:, refunded_by: actor).run
        target.reload
      when "approve_organization" then target.mark_approved!
      when "set_ach_speed" then target.update!(same_day: parameters.fetch("same_day"))
      when "reject_organization" then EventService::Reject.new(target).run
      when "fail_wise_transfer" then target.mark_failed!(parameters["reason"])
      when "fail_paypal_transfer" then target.mark_failed!
      when "fulfill_disbursement" then target.mark_in_transit!
      when "cancel_payment" then target.mark_canceled!(actor)
      when "claim_point_of_contact" then target.update!(point_of_contact: actor)
      when "toggle_fee_waiver_eligibility" then target.update!(fee_waiver_eligible: !target.fee_waiver_eligible?)
      when "set_running_balance" then target.update!(running_balance_enabled: parameters.fetch("running_balance_enabled"))
      when "set_workspace_immunity" then target.update!(immune_to_revocation: parameters.fetch("immune_to_revocation"))
      when "assign_organizer_removal" then target.update!(assignee: actor)
      when "unassign_organizer_removal" then target.update!(assignee: nil)
      when "close_organizer_removal"
        raise ArgumentError, "Request is already closed" if target.closed_at?
        raise ActiveRecord::RecordInvalid, target unless target.close(actor)
      when "reopen_organizer_removal"
        raise ActiveRecord::RecordInvalid, target unless target.open
      when "cancel_workspace_revocation"
        target.revocation.destroy!
        target.association(:revocation).reset
      when "make_card_design_common" then target.update!(common: true, event: nil)
      when "make_card_design_unlisted" then target.update!(common: false)
      when "assign_canonical_transaction"
        return [map_canonical_transaction!(target, Event.find(parameters.fetch("event_id")), actor)]
      when "create_invoice"
        sponsor = target.sponsors.find(parameters.fetch("sponsor_id"))
        amount = positive_cents!(parameters)
        due_date = Date.iso8601(parameters.fetch("due_date")).in_time_zone
        item_description = parameters.fetch("item_description")
        mode = live_provider_mode(action_name, target, parameters)
        if mode == "demo_adapter"
          invoice = sponsor.invoices.create!(creator: actor, due_date:, item_description:, item_amount: amount, status: :open)
          return [invoice, nil, DemoProvider::SYNC]
        end
        return [target, "deferred_external_provider"] if mode == "unavailable"

        invoice = InvoiceService::Create.new(
          event_id: target.id, due_date:, item_description:, item_amount: Money.from_cents(amount, "USD").to_d,
          current_user: actor, sponsor_id: sponsor.id, sponsor_name: sponsor.name, sponsor_email: sponsor.contact_email,
          sponsor_address_line1: sponsor.address_line1, sponsor_address_line2: sponsor.address_line2,
          sponsor_address_city: sponsor.address_city, sponsor_address_state: sponsor.address_state,
          sponsor_address_postal_code: sponsor.address_postal_code, sponsor_address_country: sponsor.address_country
        ).run
        return [invoice]
      when "freeze_organization" then target.update!(financially_frozen: true)
      when "delete_demo_organization" then target.destroy!
      when "update_event_settings"
        target.update!(parameters.except("plan", "wire_minimum_exempt", "custom_fee_cents", "custom_fee_memo"))
        target.plan.mark_inactive!(parameters["plan"]) if parameters.key?("plan") && target.plan.type != parameters["plan"]
        if parameters.key?("wire_minimum_exempt")
          if parameters["wire_minimum_exempt"]
            Flipper.enable_actor(:exempt_from_wire_minimum, target)
          else
            Flipper.disable_actor(:exempt_from_wire_minimum, target)
          end
        end
        if parameters.key?("custom_fee_cents")
          target.fees.create!(memo: parameters.fetch("custom_fee_memo"), amount_cents_as_decimal: parameters.fetch("custom_fee_cents"),
                              event_sponsorship_fee: target.revenue_fee, reason: :manual)
        end
      when "add_event_to_group", "remove_event_from_group"
        group = Event::Group.find(parameters.fetch("event_group_id"))
        if action_name == "add_event_to_group"
          group.memberships.find_or_create_by!(event: target)
        else
          group.memberships.find_by!(event: target).destroy!
        end
      when "cancel_invitation", "resend_invitation"
        raise ArgumentError, "Invitation is no longer pending" unless invitation_pending?(target)

        if action_name == "cancel_invitation"
          raise ActiveRecord::RecordInvalid, target unless target.cancel
        else
          target.deliver
          return [target, nil, { "delivery_status" => "queued" }]
        end
      when "cancel_ach_transfer", "reject_wise_transfer", "reject_paypal_transfer", "cancel_disbursement"
        target.mark_rejected!
      when "approve_wise_transfer"
        ensure_dashboard_payable!(target)
        ensure_dashboard_transfer_limit!(target, target.quoted_usd_amount_cents, actor)
        target.mark_approved!
      when "request_reimbursement_changes"
        if parameters["content"].present?
          target.comments.create!(content: parameters["content"], user: actor, action: :changes_requested)
        end
        target.mark_draft!
      when "archive_invoice" then target.update!(archived_at: Time.current, archived_by: actor)
      when "unarchive_invoice" then target.update!(archived_at: nil, archived_by: nil)
      when "void_contract" then target.mark_voided!
      when "activate_event_application"
        demo = DemoProvider.for_action?(action_name, target)
        target.activate_event!(risk_level: parameters.fetch("risk_level"), point_of_contact: actor, sync_external: !demo)
        return [target, nil, DemoProvider::SYNC] if demo
      when "cancel_recurring_donation"
        raise ArgumentError, "Recurring donation is already canceled" if target.canceled?

        if DemoProvider.for_action?(action_name, target)
          target.update!(stripe_status: :canceled, canceled_at: Time.current)
          return [target, nil, DemoProvider::SYNC]
        end
        return [target, "deferred_external_provider"] unless provider_available?(Stripe.api_key)

        target.cancel!
      when "update_card_controls" then target.update!(cash_withdrawal_enabled: parameters.fetch("cash_withdrawal_enabled"))
      when "resend_contract"
        target.parties.find(parameters.fetch("party_id")).notify
        return [target, nil, { "delivery_status" => "queued" }]
      when "revoke_workspace"
        raise ArgumentError, "Workspace already has a revocation" if target.revocation

        target.create_revocation!(reason: :other, other_reason: parameters.fetch("reason"))
      when *DASHBOARD_CREATIONS
        record = dashboard_record(action_name, target, parameters, actor)
        record.save!
        return [record]
      when "activate_card_grant"
        raise ArgumentError, "Grant already has an issued card" if target.stripe_card
        raise ArgumentError, "The recipient must verify their phone first" unless target.user&.phone_number_verified_or_bypassed?

        if DemoProvider.eligible?(target, Stripe.api_key)
          DemoProvider.activate_grant!(target)
          return [target, nil, DemoProvider::SYNC]
        end
        return [target, "deferred_external_provider"] unless provider_available?(Stripe.api_key)
        raise ArgumentError, "A browser session with an IP address is required" if user_session&.ip.blank?

        target.create_stripe_card(user_session.ip)
      when "cancel_card_grant", "cancel_card"
        card = target.is_a?(CardGrant) ? target.stripe_card : target
        raise ArgumentError, "Card is already canceled" if action_name == "cancel_card" && card.canceled?

        if card && !card.canceled? && DemoProvider.eligible?(card, Stripe.api_key)
          DemoProvider.cancel_card!(card, actor:)
          target.reload
          return [target, nil, DemoProvider::SYNC]
        end
        return [target, "deferred_external_provider"] if card && !provider_available?(Stripe.api_key)

        target.is_a?(CardGrant) ? target.cancel!(actor) : target.cancel!(canceled_by: actor)
      when "top_up_card_grant"
        target.topup!(amount_cents: positive_cents!(parameters), topped_up_by: actor)
      when "withdraw_card_grant"
        target.withdraw!(amount_cents: positive_cents!(parameters), withdrawn_by: actor)
      when "override_phone_verification"
        target.update!(phone_number_verification_bypassed: parameters.fetch("bypassed"))
      when "approve_check", "stop_check_payment", "send_real_time_ach"
        return perform_column_dashboard!(action_name, target, actor, column_key)
      when "retry_reimbursement_payout", "reverse_reimbursement_payout"
        return perform_payout_dashboard!(action_name, target, actor, column_key)
      when "send_wise_transfer"
        raise ArgumentError, "Wise transfer must already be approved" unless target.approved?

        amount = positive_cents!(parameters)
        approved_amount = target.approval_attempts.approved.maximum(:attempted_amount_cents) || target.quoted_usd_amount_cents.to_i
        ensure_dashboard_transfer_limit!(target, amount, actor) if amount > approved_amount
        target.assign_attributes(usd_amount_cents: amount, wise_id: parameters.fetch("wise_id"), wise_recipient_id: parameters.fetch("wise_recipient_id"))
        target.mark_sent!
        return [target, nil, DemoProvider::SYNC] if DemoProvider.eligible?(target, column_key)
      when "send_paypal_transfer"
        raise ArgumentError, "PayPal transfer is no longer pending" unless target.pending?

        demo = DemoProvider.eligible?(target, column_key)
        raise ArgumentError, "Confirm the PayPal payment before recording its approval" unless parameters["confirmed_manually_sent"] == true

        ensure_dashboard_transfer_limit!(target, target.amount_cents, actor)
        target.mark_approved!
        return [target, nil, DemoProvider::SYNC] if demo
      when "verify_workspace"
        key = Credentials.fetch(:GVERIFY)
        if DemoProvider.eligible?(target, key)
          target.mark_verifying! if target.may_mark_verifying?
          target.mark_verified!
          return [target, nil, DemoProvider::SYNC]
        end
        return [target, "deferred_external_provider"] unless provider_available?(key)

        GSuiteService::Verify.new(g_suite_id: target.id).run
        target.reload
      end
      [target]
    end

    def verify_workspaces!(reviewed)
      ids = reviewed.fetch("workspace_ids")
      return [nil, "no_eligible_workspaces"] if ids.empty?

      if provider_available?(Credentials.fetch(:GVERIFY))
        GSuite::VerifyAllJob.perform_later(ids)
        return [nil, "queued", { queued_workspace_ids: ids }]
      end

      workspaces = GSuite.verifying.where(id: ids).order(:id).lock
      unless workspaces.map(&:id) == ids && workspaces.all? { |workspace| DemoProvider.for_action?("verify_workspace", workspace) }
        raise ArgumentError, "The reviewed details changed; submit a new request"
      end

      workspaces.each(&:mark_verified!)
      [nil, nil, DemoProvider::SYNC.merge(verified_workspace_ids: ids)]
    end

    def referral_record(action_name, target, parameters, actor)
      if action_name == "create_referral_program"
        Referral::Program.new(name: parameters.fetch("name"), redirect_to: parameters["redirect_to"].presence, creator: actor)
      else
        target.links.build(name: parameters.fetch("name"), slug: parameters["slug"].presence, creator: actor)
      end
    end

    def disbursement_categories(target, parameters)
      if target.repayment_split_id? || Repayment.repaying_transfers.exists?(target.id)
        raise ArgumentError, "Set categories for linked repayments on the HCB dashboard"
      end
      raise ArgumentError, "Supply at least one transaction category" if parameters.empty?
      raise ArgumentError, "Categories must be slugs or null" unless parameters.values.all? { |value| value.nil? || value.is_a?(String) }

      parameters.to_h do |field, slug|
        [field.delete_suffix("_slug"), (TransactionCategory.find_or_initialize_by(slug:) if slug.present?)]
      end
    end

    def perform_column_dashboard!(action_name, target, actor, key)
      case action_name
      when "approve_check"
        raise ArgumentError, "Check is no longer pending" unless target.pending?
      when "send_real_time_ach"
        raise ArgumentError, "ACH must be pending and unscheduled" unless target.pending? && target.scheduled_on.nil? && target.column_id.nil?
      end

      demo = DemoProvider.eligible?(target, key)
      return [target, "deferred_external_provider"] unless demo || provider_available?(key)

      unless action_name == "stop_check_payment"
        ensure_dashboard_payable!(target)
        ensure_dashboard_transfer_limit!(target, target.amount, actor) if demo || action_name == "approve_check"
      end
      if demo
        DemoProvider.change_column_transfer!(action_name, target, actor:)
        return [target, nil, DemoProvider::SYNC]
      end

      case action_name
      when "approve_check" then target.send_check!(approved_by: actor)
      when "stop_check_payment" then target.stop!
      when "send_real_time_ach" then target.approve!(actor, send_realtime: true)
      end
      [target]
    end

    def perform_payout_dashboard!(action_name, report, actor, key)
      holding = report.payout_holding || raise(ArgumentError, "No payout holding")
      holding.with_lock do
        raise ArgumentError, "Payout is no longer failed" unless holding.failed?

        if action_name == "retry_reimbursement_payout"
          method = report.payout_method
          raise ArgumentError, "A supported, active, non-Wise payout method is required" if !method || method.unsupported? || method.archived? || method.details.is_a?(LegalEntity::PayoutMethod::WiseTransfer)

          holding.queue_retry!
          return [report, nil, DemoProvider::SYNC] if DemoProvider.eligible?(report, key)
        elsif DemoProvider.eligible?(report, key)
          DemoProvider.reverse_payout!(report, holding, actor:)
          return [report, nil, DemoProvider::SYNC]
        elsif provider_available?(key)
          holding.reverse!(reversed_by: actor)
        else
          return [report, "deferred_external_provider"]
        end
      end
      [report]
    end

    def ensure_dashboard_payable!(target)
      payment = target.try(:payment)
      return unless payment

      entity = payment.legal_entity
      raise ArgumentError, "The payment recipient is not payable" if entity.tin_banned? || entity.archived? || !entity.payable?(requires_tax_form: payment.requires_tax_form)
    end

    def invitation_pending?(invite)
      !invite.accepted? && !invite.rejected? && !invite.cancelled?
    end

    def ensure_dashboard_transfer_limit!(target, amount_cents, actor)
      GovernanceService::Admin::Transfer::Approval.new(transfer: target, amount_cents:, user: actor).ensure_may_approve!
    end

  end
end
