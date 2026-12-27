# frozen_string_literal: true

module TransactionGroupingEngine
  module Transaction
    # Preloads associations that `EventsController.filter_transaction_type`
    # reads on each settled row. Without this, each lambda walks
    # `t.local_hcb_code.<predicate>?` (and, for some types, deeper lazy
    # lookups) once per row — an N+1 that takes seconds on large orgs.
    #
    # Mutates the passed-in transactions in place. No-op when `type` is blank.
    class FilterTypePreloader
      def initialize(settled_transactions:, type:)
        @settled_transactions = settled_transactions
        @type = type
      end

      def run!
        return if @type.blank? || @settled_transactions.none?

        preload_local_hcb_code!
        preload_disbursements! if @type == "hcb_transfer"
        preload_canonical_transactions! if @type.in?(%w[card_charge fiscal_sponsorship_fee])
        preload_fee_payments! if @type == "fiscal_sponsorship_fee"
      end

      private

      # `refund` reads `local_hcb_code.ct.raw_stripe_transaction` and the code's amount.
      def preload_local_hcb_code!
        hcb_codes = ::HcbCode.where(hcb_code: @settled_transactions.map(&:hcb_code))
        hcb_codes = hcb_codes.includes(canonical_transactions: :transaction_source) if @type == "refund"
        @hcb_codes_by_code = hcb_codes.index_by(&:hcb_code)
        @settled_transactions.each { |t| t.local_hcb_code = @hcb_codes_by_code[t.hcb_code] }
      end

      # `hcb_transfer` reads `outgoing_disbursement` / `incoming_disbursement`,
      # both of which are otherwise unmemoized `Disbursement.find_by` calls.
      def preload_disbursements!
        disbursement_hcb_codes = @hcb_codes_by_code.values.select { |hc| hc.outgoing_disbursement? || hc.incoming_disbursement? }
        disbursements_by_id = ::Disbursement.where(id: disbursement_hcb_codes.map(&:hcb_i2)).index_by(&:id)
        disbursement_hcb_codes.each do |hc|
          disbursement = disbursements_by_id[hc.hcb_i2.to_i]
          hc.outgoing_disbursement = disbursement&.outgoing_disbursement if hc.outgoing_disbursement?
          hc.incoming_disbursement = disbursement&.incoming_disbursement if hc.incoming_disbursement?
        end
      end

      # `card_charge` reads `t.raw_stripe_transaction`, which walks
      # `ct -> transaction_source` — both lazy lookups per row.
      def preload_canonical_transactions!
        ct_ids = @settled_transactions.flat_map(&:canonical_transaction_ids)
        cts_by_id = ::CanonicalTransaction.where(id: ct_ids).index_by(&:id)
        stripe_source_ids = cts_by_id.values.select { |ct| ct.transaction_source_type == ::RawStripeTransaction.name }.map(&:transaction_source_id)
        rsts_by_id = ::RawStripeTransaction.where(id: stripe_source_ids).index_by(&:id)
        cts_by_id.each_value do |ct|
          ct.raw_stripe_transaction = rsts_by_id[ct.transaction_source_id] if ct.transaction_source_type == ::RawStripeTransaction.name
        end
        @settled_transactions.each do |t|
          t.canonical_transactions = t.canonical_transaction_ids.filter_map { |id| cts_by_id[id] }
                                      .sort_by { |ct| [ct.date, ct.id] }.reverse
        end
      end

      # `fiscal_sponsorship_fee` reads `t.fee_payment?`, which looks up each
      # canonical transaction's fee.
      def preload_fee_payments!
        canonical_transactions = @settled_transactions.flat_map(&:canonical_transactions)
        hack_club_fee_ct_ids = ::Fee.hack_club_fee
                                    .joins(:canonical_event_mapping)
                                    .where(canonical_event_mappings: { canonical_transaction_id: canonical_transactions.map(&:id) })
                                    .pluck("canonical_event_mappings.canonical_transaction_id")
                                    .to_set
        canonical_transactions.each { |ct| ct.fee_payment = hack_club_fee_ct_ids.include?(ct.id) }
      end

    end
  end
end
