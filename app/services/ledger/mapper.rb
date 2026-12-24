# frozen_string_literal: true

class Ledger
  class Mapper
    SYSTEM = :__system__

    def initialize(ledger_item:)
      @ledger_item = ledger_item
      @ledger_item.reload
    end

    # `force:` overrides the "don't touch what a human mapped" guard. It exists
    # for the admin ledger item process page, where hitting "map automatically"
    # is an explicit request to hand the item back to the system.
    def run(force: false)
      return if !force && @ledger_item.primary_mapping&.mapped_by_human?

      preload_transaction_sources!
      return if (ledger = calculate_ledger).nil?

      Ledger::Mapping.map_primary!(ledger:, ledger_item: @ledger_item, mapped_by: SYSTEM)
    end

    # The Event or CardGrant `run` would map this item to, computed without
    # creating a Ledger (or anything else). Used to preview a mapping on the
    # admin ledger item process page.
    def suggested_owner
      preload_transaction_sources!

      calculate_card_grant || calculate_event
    end

    private

    # calculate_card_grant and calculate_event both iterate every canonical_(pending_)transaction
    # and read its raw/(poly)morphic transaction (raw_column_transaction, raw_stripe_transaction,
    # etc.). Without this, each ct/cpt beyond the first triggers its own SELECT to load that
    # association; batch-loading them here turns that into one query per type.
    def preload_transaction_sources!
      ActiveRecord::Associations::Preloader.new(
        records: @ledger_item.canonical_transactions,
        associations: :transaction_source
      ).call

      ActiveRecord::Associations::Preloader.new(
        records: @ledger_item.canonical_pending_transactions,
        associations: [:raw_pending_stripe_transaction, :raw_pending_column_transaction]
      ).call
    end

    def calculate_event
      event_from_linked_object ||
        event_from_fee_reimbursement_group ||
        event_from_canonical_transactions ||
        event_from_stripe_top_up ||
        event_from_interest ||
        event_from_svb_sweep ||
        event_from_canonical_pending_transactions
    end

    # An intended item (a linked object but no transactions yet, e.g. an invoice
    # that's been created but not paid) can still be placed on its event's
    # ledger. Once transactions exist, they — not the linked object — determine
    # the ledger.
    def event_from_linked_object
      return unless @ledger_item.intended?

      @ledger_item.linked_object.try(:event)
    end

    # The exception to the above: a fee reimbursement group stays on its event's
    # ledger once its top-ups' bank debits are on it. Nothing on those debits
    # points back to the group, so the transaction rules would otherwise send
    # them to NOEVENT via the Stripe top-up rule.
    def event_from_fee_reimbursement_group
      return unless @ledger_item.linked_object_type == "FeeReimbursementGroup"

      @ledger_item.linked_object.event
    end

    def calculate_ledger
      if card_grant = calculate_card_grant
        Ledger.find_or_create_by!(primary: true, card_grant:)
      elsif event = calculate_event
        Ledger.find_or_create_by!(primary: true, event:)
      end
    end

    # Transactions sent to an organisation's unique Column account number.
    # Also covers ACH transfers, wires, etc. which are sent using this number.
    def event_from_canonical_transactions
      @ledger_item.canonical_transactions.each do |ct|
        if ct.raw_column_transaction.present?
          column_account_number = Column::AccountNumber.find_by(
            column_id: ct.raw_column_transaction.column_transaction["account_number_id"]
          )
          return column_account_number.event if column_account_number
        end

        # Map transactions on Stripe cards.
        if ct.raw_stripe_transaction.present? && (event = ct.raw_stripe_transaction.likely_event)
          return event
        end

        if (event = ct.linked_object_v2.try(:event))
          return event
        end

        # Fallback, see if any linked objects have an event.
        if (event = ct.linked_object.try(:event))
          return event
        end
      end

      nil
    end

    # Stripe top-ups should always be mapped to NOEVENT
    def event_from_stripe_top_up
      return unless @ledger_item.canonical_transactions.stripe_top_up.exists?

      Event.find(EventMappingEngine::EventIds::NOEVENT)
    end

    # Interest payments should always be mapped to HACK_FOUNDATION_INTEREST
    def event_from_interest
      return unless @ledger_item.canonical_transactions.increase_interest.exists? ||
                    @ledger_item.canonical_transactions.likely_column_interest.exists? ||
                    @ledger_item.canonical_transactions.svb_sweep_interest.exists?

      Event.find(EventMappingEngine::EventIds::HACK_FOUNDATION_INTEREST)
    end

    # SVB sweep transactions should always be mapped to SVB_SWEEPS
    def event_from_svb_sweep
      return unless @ledger_item.canonical_transactions.to_svb_sweep_account.exists? ||
                    @ledger_item.canonical_transactions.from_svb_sweep_account.exists? ||
                    @ledger_item.canonical_transactions.hcb_sweep.exists? ||
                    @ledger_item.canonical_transactions.svb_sweep_account.exists?

      Event.find(EventMappingEngine::EventIds::SVB_SWEEPS)
    end

    # If we're unable to calculate the event from the canonical transactions
    # or there are no canonical transactions, we use CPTs.
    def event_from_canonical_pending_transactions
      @ledger_item.canonical_pending_transactions.each do |cpt|
        # See if linked_object (eg. increase_check, paypal_transfer, wire, etc.) has an event
        if (event = cpt.linked_object.try(:event))
          return event
        end

        # Map transactions on Stripe cards.
        if cpt.raw_pending_stripe_transaction.present? && (event = cpt.raw_pending_stripe_transaction.likely_event)
          return event
        end

        # Use the Column account number on `raw_pending_column_transaction`
        # Currently the only `raw_pending_column_transaction`s are when someone
        # sends an ACH or wire to an organisation's account numbers
        next unless cpt.raw_pending_column_transaction

        column_account_number = Column::AccountNumber.find_by(
          column_id: cpt.raw_pending_column_transaction.column_transaction["account_number_id"]
        )
        return column_account_number.event if column_account_number
      end

      nil
    end

    # CardGrant calculation is significantly simpler.
    # At the moment, only disbursements & Stripe card transactions
    # can exist on CardGrant's ledger.
    def calculate_card_grant
      @ledger_item.canonical_transactions.each do |ct|
        if ct.raw_stripe_transaction.present? && (card_grant = ct.raw_stripe_transaction.likely_card_grant)
          return card_grant
        end

        if (card_grant = ct.linked_object.try(:subledger).try(:card_grant))
          return card_grant
        end
      end

      @ledger_item.canonical_pending_transactions.each do |cpt|
        if cpt.raw_pending_stripe_transaction.present? && (card_grant = cpt.raw_pending_stripe_transaction.likely_card_grant)
          return card_grant
        end

        if (card_grant = cpt.linked_object.try(:subledger).try(:card_grant))
          return card_grant
        end
      end

      nil
    end

  end

end
