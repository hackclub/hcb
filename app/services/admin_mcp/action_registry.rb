# frozen_string_literal: true

module AdminMcp
  module ActionRegistry
    INTERNAL = %w[add_internal_comment update_internal_comment delete_internal_comment add_tag remove_tag].freeze
    APPROVAL = %w[
      approve_ach_transfer reject_ach_transfer create_disbursement approve_disbursement create_organization
      approve_reimbursement_report reject_reimbursement_report freeze_card_grant unfreeze_card_grant invite_user
      remove_user_from_organization send_wire approve_event_application reject_event_application lock_user_cards
      unlock_user_cards update_event_public_message update_transfer_limit archive_organization unarchive_organization
      lock_card unlock_card cancel_check refund_donation add_contract_comment unfreeze_organization update_event_name
      toggle_event_transparency void_invoice mark_invoice_paid reject_disbursement approve_workspace submit_check_deposit
    ].freeze
    PROHIBITED = %w[
      impersonate_user change_user_email change_user_password reset_user_2fa issue_login_code bypass_sign_in
      grant_admin change_access_level promote_user create_api_token create_user_session
    ].freeze
    MONEY_MOVEMENT = %w[approve_ach_transfer create_disbursement approve_disbursement approve_reimbursement_report send_wire refund_donation].freeze
    SUDO_ACTIONS = %w[approve_ach_transfer approve_disbursement approve_reimbursement_report send_wire update_transfer_limit].freeze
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
    }.freeze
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
      "add_contract_comment"        => %w[content],
      "refund_donation"             => %w[amount_cents],
      "update_event_name"           => %w[name],
      "toggle_event_transparency"   => %w[is_public],
      "mark_invoice_paid"           => %w[reason],
      "submit_check_deposit"        => %w[column_id],
    }.freeze
    PARAMETER_TYPES = {
      "amount_cents" => "integer", "tag_id" => "integer or string", "unfreeze" => "boolean", "is_public" => "boolean",
      "event_id" => "integer or string", "source_event_id" => "integer or string", "destination_event_id" => "integer or string",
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
    }.freeze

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
      large = MONEY_MOVEMENT.include?(action_name) && parameters.with_indifferent_access[:amount_cents].to_i >= 100_000
      reasons = []
      reasons << "Money movement of $1,000 or more" if large
      reasons << "ACH transfer approval" if action_name == "approve_ach_transfer"
      high = reasons.any?
      reasons << "Money movement" if !high && MONEY_MOVEMENT.include?(action_name)
      reasons << "Organization creation" if action_name == "create_organization"
      reasons << "Card access change" if action_name.in?(%w[freeze_card_grant unfreeze_card_grant lock_user_cards unlock_user_cards lock_card unlock_card])
      reasons << "Organization financial access change" if action_name == "unfreeze_organization" || parameters["unfreeze"]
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

    def resolve_target(action_name, type, id)
      types = TARGETS.fetch(action_name)
      return if types.empty? && type.blank? && id.blank?

      type = "Contract" if action_name == "add_contract_comment" && type.to_s.start_with?("Contract::")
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
      when "add_contract_comment"
        checker.authorize!(Contract, to: :create?)
        checker.authorize!(Comment.new(commentable: target, user:, admin_only: true), to: :create?)
      when "cancel_check"
        raise Authz::Forbidden unless user.admin?

        checker.authorize!(target, to: :reject?)
      when "approve_workspace"
        checker.authorize!(target, to: :update?)
      when "submit_check_deposit"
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
      else
        rule = REVIEW_RULES.fetch(action_name) { action_name == "approve_reimbursement_report" ? :admin_approve? : :"#{action_name.split('_').first}?" }
        checker.authorize!(target, to: rule)
        if action_name.in?(%w[approve_disbursement reject_disbursement]) && target.repayment_split_id?
          raise ArgumentError, "Review repayment splits on the HCB transfer dashboard"
        end
      end
    end

    def execution_effect(action_name)
      case action_name
      when "create_disbursement" then "Creates a disbursement in reviewing state; does not release external funds immediately."
      when "approve_disbursement" then "Approves or schedules the existing disbursement for processing."
      when "reject_disbursement" then "Rejects the disbursement without releasing funds. Review repayment splits in the HCB dashboard."
      when "approve_workspace" then "Queues retrieval of the Google Workspace verification key, as in the staff dashboard."
      when "submit_check_deposit" then "Verifies the existing Column check and marks a manually submitted deposit as submitted."
      when "approve_ach_transfer" then "Approves the ACH for sending or schedules it for its existing date."
      when "reject_ach_transfer" then "Rejects the ACH without sending it."
      when "cancel_check" then "Rejects a pending check without printing or sending it. Read-only legacy checks cannot be canceled."
      when "send_wire" then "Sends the existing wire through Column if the provider is available."
      when "archive_organization" then "Hides the organization from dashboard listings; it does not freeze finances."
      when "unarchive_organization" then "Restores the organization to dashboard listings."
      when "lock_user_cards" then "Clears any card-locking exception and reapplies receipt-locking rules."
      when "unlock_user_cards" then "Suppresses receipt-based card locking for 24 hours and reevaluates the lock."
      when "invite_user" then "Sends a team invitation with the reviewed role; it does not grant access before acceptance."
      when "remove_user_from_organization" then "Removes the team position and cancels that member's non-grant cards for the organization."
      when "unfreeze_organization" then "Removes the financial freeze using the same organization validations as the dashboard."
      when "toggle_event_transparency" then "Changes whether the organization's finances are public."
      when "refund_donation" then "Refunds the specified amount of a settled donation through Stripe."
      when "mark_invoice_paid" then "Closes the invoice (including on Stripe if linked) and records an out-of-band payment in HCB."
      end
    end

    def enforce_scope!(context, action_name, target, parameters)
      return if context.connection.scoped_records.blank?

      records = case target
                when nil then []
                when Disbursement then [target.source_event, target.event]
                when Comment then [scope_record(target.commentable)]
                else [scope_record(target)]
                end
      records << disbursement_for(target, parameters).event if action_name == "create_disbursement"
      raise Authz::Forbidden if records.empty? || records.any? { |record| !record || !context.record_in_scope?(record) }
    end

    def scope_record(target)
      return target unless target.is_a?(Ledger::Item)

      target.primary_ledger&.card_grant || target.primary_ledger&.event
    end

    def facts(action_name, target, parameters, destination: nil)
      case action_name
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
      when "submit_check_deposit"
        column_id = parameters.fetch("column_id")
        raise ArgumentError, "Invalid Column check ID" unless column_id.is_a?(String) && column_id.match?(/\A[a-z]+_[A-Za-z0-9]+\z/)

        { "amount_cents" => target.amount_cents, "source" => target.event.name, "record" => column_id, "record_version" => target.updated_at.iso8601(6) }
      when "approve_reimbursement_report", "reject_reimbursement_report"
        { "amount_cents" => target.amount_to_reimburse_cents, "currency" => target.currency, "recipient" => target.user.name, "recipient_id" => target.user_id, "source" => target.event&.name }
      when "freeze_card_grant", "unfreeze_card_grant"
        { "recipient" => target.user&.name || target.event.name, "recipient_id" => target.user_id, "source" => target.event.name, "card_id" => target.stripe_card_id }
      when "send_wire"
        { "amount_cents" => target.usd_amount_cents, "recipient" => target.recipient_name, "source" => target.event.name, "record_version" => target.updated_at.iso8601(6) }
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
      [action_name.humanize, amount, ("to #{details['recipient']}" if details["recipient"]), ("from #{details['source']}" if details["source"]), details["tag"], details["record"]].compact.join(" ")
    end

    def execute_action!(action_name:, target:, parameters:, acting_user:, connection:, approved_by: nil, approval_item: nil, agent_reason: nil, reviewed_facts: nil, user_session: nil)
      classification = classify(action_name)
      context = Context.new(connection:)
      policy = context.effective_action_policy(action_name, classification)
      raise Authz::Forbidden if policy == "block" || (policy == "require_approval" && approved_by.nil?)

      parameters = parameters_for(action_name, parameters)
      AuditLog.transaction(requires_new: true) do
        target&.reload(lock: "FOR NO KEY UPDATE")
        enforce_scope!(context, action_name, target, parameters)
        authorize!(action_name, target, parameters, user: context.effective_user)
        raise Authz::Forbidden if action_name == "update_transfer_limit" && (!user_session || user_session.user_id != acting_user.id)

        authorize!(action_name, target, parameters, user: acting_user, user_session:)
        if approved_by && approval_item && facts(action_name, target, parameters) != (reviewed_facts || approval_item.parameters.fetch("reviewed_facts"))
          raise ArgumentError, "The reviewed details changed; submit a new request"
        end

        before = action_name == "create_disbursement" ? {} : state(action_name, target, parameters)
        result, outcome = perform!(action_name, target, parameters, acting_user, connection.user)
        after = state(action_name, result, parameters)
        after["outcome"] = outcome if outcome
        log = AuditLog.create!(
          connection:, user: connection.user, action_name:, target_type: result.class.name, target_id: result.id,
          before_state: before, after_state: after, needed_approval: approved_by.present?,
          reversible: classification == :internal_reversible && before != after,
          approved_by_user: approved_by, approval_item:, agent_reason:
        )
        { id: result.id, audit_log_id: log.id, target_type: log.target_type, target_id: log.target_id, outcome: outcome || "executed" }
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
        when "void_invoice", "mark_invoice_paid"
          { "status" => target.aasm_state, "manually_marked_as_paid_at" => target.manually_marked_as_paid_at&.iso8601 }
        when "archive_organization", "unarchive_organization" then { "hidden" => target.hidden? }
        when "update_event_public_message" then { "public_message" => target.public_message }
        when "lock_user_cards", "unlock_user_cards"
          { "cards_locked" => target.cards_locked?, "suppressed_until" => target.card_locking_suppressed_until&.iso8601 }
        when "update_transfer_limit" then { "amount_cents" => transfer_limit(target).amount_cents }
        when "remove_user_from_organization" then { "removed" => target.deleted? }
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

    def perform!(action_name, target, parameters, actor, requester)
      case action_name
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

        column_key = Credentials.fetch(:COLUMN, ColumnService::ENVIRONMENT, :API_KEY)
        return [target, "deferred_external_provider"] unless target.scheduled_on.present? || provider_available?(column_key)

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
        return [target, "deferred_external_provider"] unless provider_available?(Stripe.api_key)

        card.freeze!(frozen_by: actor)
        raise ArgumentError, "Card freeze was not confirmed" unless card.frozen?
      when "unfreeze_card_grant"
        card = target.stripe_card
        card.lock!
        raise ArgumentError, "Card grant does not have a frozen card" unless target.active? && card.frozen?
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
        cards = target.stripe_cards.where(card_grant_id: nil).reject(&:canceled?)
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

        column_key = Credentials.fetch(:COLUMN, ColumnService::ENVIRONMENT, :API_KEY)
        return [target, "deferred_external_provider"] unless provider_available?(column_key)

        GovernanceService::Admin::Transfer::Approval.new(transfer: target, amount_cents: target.usd_amount_cents, user: actor).ensure_may_approve!
        target.send_wire!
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
        target.update!(card_locking_suppressed_until: 24.hours.from_now)
        UserService::UpdateCardLocking.new(user: target).run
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
        return [target, "deferred_external_provider"] unless provider_available?(Stripe.api_key)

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
        return [target, "deferred_external_provider"] unless provider_available?(Credentials.fetch(:GVERIFY))

        GSuite::SetVerificationKeyJob.perform_later(target.id)
        return [target, "queued"]
      when "submit_check_deposit"
        raise ArgumentError, "Check deposit is not awaiting manual submission" unless target.manual_submission_required? && target.column_id.nil? && target.increase_id.nil?
        return [target, "deferred_external_provider"] unless provider_available?(Credentials.fetch(:COLUMN, ColumnService::ENVIRONMENT, :API_KEY))

        column_id = parameters.fetch("column_id")
        ColumnService.get("/transfers/checks/#{column_id}")
        target.update!(column_id:, status: :submitted)
      when "refund_donation"
        raise ArgumentError, "Only settled, unrefunded donations can be refunded" unless !target.refunded? && target.canonical_transactions.any?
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

  end
end
