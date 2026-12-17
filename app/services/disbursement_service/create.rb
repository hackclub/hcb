# frozen_string_literal: true

module DisbursementService
  class Create
    include ::Shared::AmpleBalance

    # This service raises exceptions that should ideally be displayed to the end
    # user (e.g. insufficient funds) as they are best placed to address those
    # issues.
    class UserError < ArgumentError; end

    def initialize(
      source_event_id:,
      destination_event_id:,
      name:,
      amount:,
      requested_by_id:,
      fulfilled_by_id: nil,
      destination_subledger_id: nil,
      scheduled_on: nil,
      source_subledger_id: nil,
      should_charge_fee: false,
      skip_auto_approve: false,
      fronted: false,
      source_transaction_category_slug: nil,
      destination_transaction_category_slug: nil,
      payment_category_slug: nil,
      category_assignment_strategy: "manual",
      transfer_type: nil,
      repaid_ledger_item_id: nil,
      idempotency_key: nil
    )
      @source_event_id = source_event_id
      @source_event = Event.find(@source_event_id)
      @destination_event_id = destination_event_id
      @destination_event = Event.find(@destination_event_id)
      @destination_subledger_id = destination_subledger_id
      @source_subledger_id = source_subledger_id
      @name = name
      @amount = amount
      @requested_by_id = requested_by_id
      @fulfilled_by_id = fulfilled_by_id
      @scheduled_on = scheduled_on
      @should_charge_fee = should_charge_fee
      @skip_auto_approve = skip_auto_approve
      @fronted = fronted
      @source_transaction_category_slug = source_transaction_category_slug
      @destination_transaction_category_slug = destination_transaction_category_slug
      @payment_category_slug = payment_category_slug
      @category_assignment_strategy = category_assignment_strategy
      @transfer_type = transfer_type
      @repaid_ledger_item = Ledger::Item.find(repaid_ledger_item_id) if repaid_ledger_item_id
      @idempotency_key = idempotency_key.presence
      @replayed = false
    end

    # True if `run` returned an existing disbursement matching the idempotency key
    # instead of creating one.
    def replayed? = @replayed

    def run
      raise ArgumentError, "amount is required" unless @amount
      raise ArgumentError, "amount_cents must be greater than 0" unless amount_cents > 0

      validate_transfer_type!

      @source_event.with_lock do
        if (existing = idempotent_replay)
          @replayed = true
          next existing
        end

        if @source_subledger_id.present?
          raise UserError, "You don't have enough money to make this disbursement." unless Subledger.find(@source_subledger_id).card_grant.balance_cents >= amount_cents || requested_by_admin?
        else
          raise UserError, "You don't have enough money to make this disbursement." unless ample_balance?(amount_cents, @source_event) || requested_by_admin?
        end

        ActiveRecord::Base.transaction do
          # Two transfers repaying the same transaction at once would both
          # fit in what's left to repay without this.
          @repaid_ledger_item&.lock!

          disbursement = Disbursement.new(attrs)
          disbursement.build_repayment(repaid_ledger_item: @repaid_ledger_item, amount_cents:) if @repaid_ledger_item
          disbursement.save!
          # An admin's override replaces the repaid expense's category across
          # its chain, so it stays on one category with the transfer.
          if disbursement.repayment && repayment_category_override.present?
            disbursement.repayment.snapshot_categories!(applied_slug: repayment_category_override)
            Repayment::Chain.new(@repaid_ledger_item).set_category!(slug: repayment_category_override)
          end

          # 1. Create the raw pending transactions
          rpodt = ::PendingTransactionEngine::RawPendingOutgoingDisbursementTransactionService::Disbursement::ImportSingle.new(disbursement:).run
          # 2. Canonize the newly added raw pending transactions
          o_cpt = ::PendingTransactionEngine::CanonicalPendingTransactionService::ImportSingle::OutgoingDisbursement.new(raw_pending_outgoing_disbursement_transaction: rpodt, category_assignment_strategy: @category_assignment_strategy).run
          # 3. Map to event
          ::PendingEventMappingEngine::Map::Single::OutgoingDisbursement.new(canonical_pending_transaction: o_cpt).run
          # 4. Front if required
          o_cpt.update(fronted: @fronted)

          if disbursement.scheduled_on.nil?
            # We only want to import Incoming Disbursements AFTER the scheduled date

            # 1. Create the raw pending transactions
            rpidt = ::PendingTransactionEngine::RawPendingIncomingDisbursementTransactionService::Disbursement::ImportSingle.new(disbursement:).run
            # 2. Canonize the newly added raw pending transactions
            i_cpt = ::PendingTransactionEngine::CanonicalPendingTransactionService::ImportSingle::IncomingDisbursement.new(raw_pending_incoming_disbursement_transaction: rpidt, category_assignment_strategy: @category_assignment_strategy).run
            # 3. Map to event
            ::PendingEventMappingEngine::Map::Single::IncomingDisbursement.new(canonical_pending_transaction: i_cpt).run
            # 4. Front if required
            i_cpt.update(fronted: @fronted)
          end

          if requested_by_admin_with_approval_permission?(disbursement) || disbursement.source_event == disbursement.destination_event # Auto-fulfill disbursements between subledgers in the same event
            disbursement.approve_by_admin(requested_by)
          end

          disbursement
        end
      end
    end

    private

    def attrs
      {
        source_event_id: source_event.id,
        requested_by:,
        source_transaction_category:,
        destination_transaction_category:,
        idempotency_key: @idempotency_key,
        **idempotent_attrs
      }
    end

    # Keys are namespaced per source event and requester, so one organizer's key
    # can never replay (or collide with) another's.
    def idempotency_scope
      { source_event_id: source_event.id, requested_by_id: @requested_by_id }
    end

    # The request-shaped attributes a replay is compared against. Kept to cheap
    # values so the replay path does no lookups or writes inside the lock.
    def idempotent_attrs
      {
        event_id: destination_event.id,
        destination_subledger_id: @destination_subledger_id,
        source_subledger_id: @source_subledger_id,
        scheduled_on: @scheduled_on,
        name: @name,
        amount: amount_cents,
        should_charge_fee: @should_charge_fee,
        transfer_type: @transfer_type
      }
    end

    MISMATCH_LABELS = { event_id: "destination" }.freeze

    # Must run before the balance check: a replay must succeed even if the
    # source event can no longer afford the original transfer.
    def idempotent_replay
      return if @idempotency_key.blank?

      existing = Disbursement.find_by(**idempotency_scope, idempotency_key: @idempotency_key)
      return unless existing

      requested = Disbursement.new(idempotent_attrs)
      mismatched = idempotent_attrs.keys.reject { |attr| existing[attr] == requested[attr] }
      if mismatched.any?
        labels = mismatched.map { |attr| MISMATCH_LABELS.fetch(attr, attr) }
        raise Errors::IdempotencyKeyMismatch, "Idempotency-Key was already used with different parameters (#{labels.join(', ')})"
      end

      existing
    end

    def requested_by
      @requested_by ||= User.find @requested_by_id if @requested_by_id
    end

    def requested_by_admin?
      !@skip_auto_approve && requested_by&.admin?
    end

    def requested_by_admin_with_approval_permission?(disbursement)
      requested_by_admin? && GovernanceService::Admin::Transfer::Approval.new(
        transfer: disbursement,
        amount_cents: disbursement.amount,
        user: requested_by,
      ).may_approve?
    end

    def amount_cents
      Monetize.parse(@amount).cents
    end

    def source_event
      @source_event ||= Event.find(@source_event_id)
    end

    def destination_event
      @destination_event ||= Event.find(@destination_event_id)
    end

    def validate_transfer_type!
      raise UserError, "Choose what kind of transfer this is." unless Disbursement.transfer_types.key?(@transfer_type)

      raise UserError, "Choose the transaction you're repaying." if @transfer_type == "repayment" && @repaid_ledger_item.nil?
      raise UserError, "Only repayments can repay transactions." if @transfer_type != "repayment" && @repaid_ledger_item

      if @transfer_type == "repayment"
        overrides = [@source_transaction_category_slug, @destination_transaction_category_slug].compact_blank
        raise UserError, "A repayment's two sides share one category." if overrides.uniq.size > 1
      end

      if @transfer_type == "payment"
        # Admins can pick any category, or set each side with the overrides.
        categorized = if requested_by&.admin?
                        slugs = [@payment_category_slug, @source_transaction_category_slug, @destination_transaction_category_slug].compact_blank
                        (@payment_category_slug.present? || (@source_transaction_category_slug.present? && @destination_transaction_category_slug.present?)) &&
                          slugs.all? { |slug| TransactionCategory::Definition::ALL.key?(slug) }
                      else
                        TransactionCategory::Definition.payment_selectable.key?(@payment_category_slug)
                      end
        raise UserError, "Choose a category for this payment." unless categorized
      end
    end

    # An explicit slug (from admins, or HCB-created transfers like card grants)
    # wins over the one implied by the transfer type.
    def source_transaction_category_slug
      return repayment_category_slug if @transfer_type == "repayment"
      return @source_transaction_category_slug if @source_transaction_category_slug.present?

      case @transfer_type
      when "transfer" then "internal-transfer"
      when "payment" then @payment_category_slug
      end
    end

    def destination_transaction_category_slug
      return repayment_category_slug if @transfer_type == "repayment"
      return @destination_transaction_category_slug if @destination_transaction_category_slug.present?

      case @transfer_type
      when "transfer" then "internal-transfer"
      when "payment" then @payment_category_slug
      end
    end

    # Both sides of a repayment take the repaid transaction's category, or
    # none if it has none, unless an admin overrode it.
    def repayment_category_slug
      return repayment_category_override if repayment_category_override.present?

      Repayment.new(repaid_ledger_item: @repaid_ledger_item).repaid_category&.slug
    end

    def repayment_category_override
      [@source_transaction_category_slug, @destination_transaction_category_slug].compact_blank.first
    end

    def source_transaction_category
      slug = source_transaction_category_slug
      return if slug.blank?

      @source_transaction_category ||= TransactionCategory.find_or_create_by!(slug:)
    end

    def destination_transaction_category
      slug = destination_transaction_category_slug
      return if slug.blank?

      @destination_transaction_category ||= TransactionCategory.find_or_create_by!(slug:)
    end

  end
end
