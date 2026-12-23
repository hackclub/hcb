# frozen_string_literal: true

module DisbursementService
  class Nightly
    def run
      return unless Disbursement.pending.present?

      Disbursement.pending.find_each(batch_size: 100) do |disbursement|
        Disbursement.transaction do
          # It may have been rejected since this batch was loaded, so lock it
          # and look again. A split's transfers are rejected together under the
          # split's lock (see Repayment::Split), so take that first.
          disbursement.repayment_split&.lock!
          disbursement.lock!
          next unless disbursement.pending?

          amount_cents = disbursement.amount
          outgoing_memo = disbursement.outgoing_disbursement.short_code_memo
          incoming_memo = disbursement.incoming_disbursement.short_code_memo

          # FS Main -> FS Operating
          ColumnService.post "/transfers/book",
                             idempotency_key: "#{disbursement.id}_outgoing",
                             amount: amount_cents,
                             currency_code: "USD",
                             sender_bank_account_id: ColumnService::Accounts::FS_MAIN,
                             receiver_bank_account_id: ColumnService::Accounts::FS_OPERATING,
                             description: outgoing_memo

          # FS Operating -> FS Main
          ColumnService.post "/transfers/book",
                             idempotency_key: "#{disbursement.id}_incoming",
                             amount: amount_cents,
                             currency_code: "USD",
                             sender_bank_account_id: ColumnService::Accounts::FS_OPERATING,
                             receiver_bank_account_id: ColumnService::Accounts::FS_MAIN,
                             description: incoming_memo
          disbursement.mark_in_transit!
        end

      end

    end

  end
end
