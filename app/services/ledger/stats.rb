# frozen_string_literal: true

class Ledger
  # Money in and out across all of HCB, for the admin homepage: settled items
  # on the ledgers of organizations that count toward HCB's stats.
  module Stats
    # Transfers between HCB organizations: no money enters or leaves HCB.
    INTERNAL_TRANSFERS = %w[Disbursement::Incoming Disbursement::Outgoing].freeze

    module_function

    # Each organization's ledger and its card grants' (as BreakdownEngine does
    # for one organization).
    def ledgers
      events = Event.not_omitted.select(:id)

      Ledger.where(primary: true, event_id: events)
            .or(Ledger.where(primary: true, card_grant_id: CardGrant.where(event_id: events).select(:id)))
    end

    def items(*conditions)
      Ledger::Query.new({
                          "$and": [
                            { status: "settled" },
                            { linked_object_type: { "$nin": INTERNAL_TRANSFERS } },
                            *conditions
                          ]
                        }).execute(ledgers:)
    end

    def money_in(*conditions) = items({ amount_cents: { "$gt": 0 } }, *conditions)
    def expenses(*conditions) = items({ amount_cents: { "$lt": 0 } }, *conditions)

    # Money in that undoes an expense rather than raising anything: a
    # merchant's refund on a card charge, or a repayment (which
    # Ledger#revenue_cents takes off revenue too).
    def expense_offsets(*conditions)
      money_in(*conditions).where(linked_object_type: "CardCharge")
                           .or(money_in(*conditions).where(id: Repayment.received_ledger_items.select(:id)))
    end

    def revenue(*conditions) = money_in(*conditions).where.not(id: expense_offsets(*conditions).select(:id))
  end

end
