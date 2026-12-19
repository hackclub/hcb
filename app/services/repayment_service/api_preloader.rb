# frozen_string_literal: true

module RepaymentService
  # Loads what the v4 API's repayment fields read for a page of transactions in
  # a few queries, rather than a few per transaction. Those are the
  # `repayment` object (`repaid_by_with_repayments` and `repays_with_repayments` in
  # Api::V4::ApplicationHelper) and a transfer's `repays`.
  class ApiPreloader
    TRANSFER_TYPES = ["Disbursement::Outgoing", "Disbursement::Incoming"].freeze

    # `transactions` are what the transaction partial renders: ledger items,
    # HCB codes, or settled or pending transactions.
    def initialize(transactions:)
      @transactions = transactions
    end

    def run!
      hcb_codes, items = hcb_codes_and_ledger_items
      return if items.empty? && hcb_codes.empty?

      # Whether each transaction was repaid or repays something
      preload(items, [{ repayments: [:disbursement, :repaying_ledger_item] }, { repaying_repayment: :repaid_ledger_item }])

      # A transfer shows what it repays on both its sides, and a repayment by
      # transfer is shown by the transfer's incoming side (or its outgoing
      # side, until it's sent).
      transfer_items = items.select { |item| item.linked_object_type.in?(TRANSFER_TYPES) }
      preload(transfer_items, :linked_object)
      disbursements = transfer_items.filter_map { |item| item.linked_object&.disbursement } +
                      items.flat_map { |item| item.repayments.filter_map(&:disbursement) } +
                      transfer_hcb_code_disbursements(hcb_codes)
      preload(disbursements, { repayment: :repaid_ledger_item })
      preload(disbursements.flat_map { |d| [d.incoming_disbursement, d.outgoing_disbursement] }, :ledger_item)
      preload(disbursements.filter_map { |d| d.incoming_disbursement.ledger_item }, { repaying_repayment: :repaid_ledger_item })

      # The transactions on the other side of each repayment, and what deciding
      # whether the viewer can see them reads
      shown = items.flat_map { |item| (helper.repaid_by_with_repayments(item) + helper.repays_with_repayments(item)).map(&:first) } +
              disbursements.filter_map { |d| d.repayment&.repaid_ledger_item }
      preload(shown, [:hcb_code, { primary_ledger: [:event, { card_grant: :event }] }])
    end

    private

    def hcb_codes_and_ledger_items
      hcb_codes = @transactions.map do |tx|
        case tx
        when Ledger::Item then tx.hcb_code
        when HcbCode then tx
        else tx.local_hcb_code
        end
      end.compact
      preload(hcb_codes, :ledger_item)

      items = @transactions.map { |tx| tx.is_a?(Ledger::Item) ? tx : nil } + hcb_codes.map(&:ledger_item)
      [hcb_codes, items.compact.uniq(&:object_id)]
    end

    # The transfer partial reads a transfer's HCB code's disbursement, which
    # each HCB code otherwise looks up on its own.
    def transfer_hcb_code_disbursements(hcb_codes)
      transfer_codes = hcb_codes.select { |code| code.incoming_disbursement? || code.outgoing_disbursement? }
      by_id = Disbursement.where(id: transfer_codes.map(&:hcb_i2)).index_by(&:id)

      transfer_codes.filter_map do |code|
        disbursement = by_id[code.hcb_i2.to_i]
        next if disbursement.nil?

        if code.incoming_disbursement?
          code.incoming_disbursement = disbursement.incoming_disbursement
        else
          code.outgoing_disbursement = disbursement.outgoing_disbursement
        end
        # The partial reads `repays` from the side's own `disbursement`
        (code.incoming_disbursement || code.outgoing_disbursement).disbursement
      end
    end

    def preload(records, associations)
      # The same row can be loaded as several objects (a disbursement reached
      # from a transfer and from a repayment, say), and each one is read, so
      # dedupe by object rather than by id.
      records = records.compact.uniq(&:object_id)
      ActiveRecord::Associations::Preloader.new(records:, associations:).call if records.any?
    end

    # The lookups themselves, so this preloads exactly what they walk.
    def helper
      @helper ||= Object.new.extend(Api::V4::ApplicationHelper)
    end

  end
end
