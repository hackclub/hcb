# frozen_string_literal: true

# == Schema Information
#
# Table name: disbursements
#
#  id                                  :bigint           not null, primary key
#  aasm_state                          :string           not null
#  amount                              :integer
#  canceled_at                         :datetime
#  deposited_at                        :datetime
#  errored_at                          :datetime
#  in_transit_at                       :datetime
#  name                                :string
#  pending_at                          :datetime
#  rejected_at                         :datetime
#  scheduled_at                        :datetime
#  scheduled_on                        :date
#  should_charge_fee                   :boolean          default(FALSE)
#  transfer_type                       :string           not null
#  created_at                          :datetime         not null
#  updated_at                          :datetime         not null
#  canceled_by_id                      :bigint
#  destination_ledger_id               :bigint           not null
#  destination_subledger_id            :bigint
#  destination_transaction_category_id :bigint
#  event_id                            :bigint
#  fulfilled_by_id                     :bigint
#  repayment_split_id                  :bigint
#  requested_by_id                     :bigint
#  source_event_id                     :bigint
#  source_ledger_id                    :bigint           not null
#  source_subledger_id                 :bigint
#  source_transaction_category_id      :bigint
#
# Indexes
#
#  index_disbursements_on_canceled_by_id                         (canceled_by_id)
#  index_disbursements_on_destination_ledger_id                  (destination_ledger_id)
#  index_disbursements_on_destination_subledger_id               (destination_subledger_id)
#  index_disbursements_on_destination_transaction_category_id    (destination_transaction_category_id)
#  index_disbursements_on_event_id                               (event_id)
#  index_disbursements_on_event_id_and_created_at_and_id         (event_id,created_at,id)
#  index_disbursements_on_fulfilled_by_id                        (fulfilled_by_id)
#  index_disbursements_on_repayment_split_id                     (repayment_split_id)
#  index_disbursements_on_requested_by_id                        (requested_by_id)
#  index_disbursements_on_source_event_id                        (source_event_id)
#  index_disbursements_on_source_event_id_and_created_at_and_id  (source_event_id,created_at,id)
#  index_disbursements_on_source_ledger_id                       (source_ledger_id)
#  index_disbursements_on_source_subledger_id                    (source_subledger_id)
#  index_disbursements_on_source_transaction_category_id         (source_transaction_category_id)
#  index_disbursements_on_updated_at                             (updated_at)
#
# Foreign Keys
#
#  fk_rails_...  (canceled_by_id => users.id)
#  fk_rails_...  (destination_ledger_id => ledgers.id)
#  fk_rails_...  (destination_transaction_category_id => transaction_categories.id)
#  fk_rails_...  (event_id => events.id)
#  fk_rails_...  (fulfilled_by_id => users.id)
#  fk_rails_...  (repayment_split_id => repayment_splits.id)
#  fk_rails_...  (requested_by_id => users.id)
#  fk_rails_...  (source_event_id => events.id)
#  fk_rails_...  (source_ledger_id => ledgers.id)
#  fk_rails_...  (source_transaction_category_id => transaction_categories.id)
#
class Disbursement
  class Base < ApplicationRecord
    self.table_name = "disbursements"

    include HasHcbCode

    # The underlying Disbursement is the same row, so reinterpret it with `becomes`
    # rather than re-SELECTing by id. See Disbursement::Shared.
    def disbursement
      @disbursement ||= becomes(::Disbursement)
    end

    def canonical_pending_transactions
      @canonical_pending_transactions ||= CanonicalPendingTransaction.where(hcb_code:)
    end

    def local_hcb_code
      @local_hcb_code ||= HcbCode.find_or_create_by(hcb_code:)
    end

    def self_label
      format_party_label(subledger, event)
    end

    def counterparty_label
      format_party_label(counterparty_subledger, counterparty_event)
    end

    private

    # A card grant is a disbursement between the same event, so we want to use the grant recipient
    # to differentiate transaction parties
    def format_party_label(subledger, event)
      card_grant = subledger&.card_grant
      card_grant ? "Grant recipient #{card_grant.user.name}" : event.name
    end

  end

end
