# frozen_string_literal: true

# == Schema Information
#
# Table name: raw_pending_outgoing_check_transactions
#
#  id                   :bigint           not null, primary key
#  amount_cents         :integer
#  date_posted          :date
#  state                :string
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  check_transaction_id :string
#
# Indexes
#
#  idx_on_check_transaction_id_ddf1f0faae  (check_transaction_id) UNIQUE
#
class RawPendingOutgoingCheckTransaction < ApplicationRecord
  monetize :amount_cents

  def date
    date_posted
  end

  def memo
    "Check to #{raw_name}".strip
  end

  def check_number
    check.check_number || "-----"
  end

  def likely_event_id
    @likely_event_id ||= check.event.id
  end

  def check
    @check ||= ::Check.find_by(id: check_transaction_id)
  end

  private

  def raw_name
    check.lob_address.name
  end

end
