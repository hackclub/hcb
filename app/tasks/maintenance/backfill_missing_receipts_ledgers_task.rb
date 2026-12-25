# frozen_string_literal: true

module Maintenance
  # Opens User#missing_receipts_ledger for every user created before it
  # existed, filled with the card charges that already need a receipt
  # (User#card_charges_missing_receipt, the pile the Receipt Bin listed until
  # then). Users created since get theirs on creation and Ledger::Item keeps
  # every ledger in step from there, so the collection only holds users still
  # without one: it shrinks as the task runs, and an interrupted run can be
  # restarted.
  #
  # Until a user is processed their Receipt Bin reads an empty ledger, so run
  # this straight after the deploy that ships it.
  class BackfillMissingReceiptsLedgersTask < MaintenanceTasks::Task
    def collection
      User.where(missing_receipts_ledger_id: nil)
    end

    def process(user)
      ledger = user.create_missing_receipts_ledger

      user.card_charges_missing_receipt.find_each do |item|
        Ledger::Mapping.map_non_primary!(ledger:, ledger_item: item, mapped_by: Ledger::Mapper::SYSTEM)
      end
    end

  end
end
