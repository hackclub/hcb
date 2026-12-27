# frozen_string_literal: true

# Links ledger items as repayments the way the totals see them: through the
# repayments table, without the categories the real flows also apply. Skips
# the checks those flows run when the link is made, so specs can build any
# shape (e.g. a chain) from bare ledger items.
module RepaymentSupport
  # Makes `incoming` the receiving side of a repayment transfer that repays
  # `repaid`. `state` is the transfer's state, a disbursement factory trait.
  def repay_by_transfer(repaid, incoming:, state: :deposited)
    disbursement = create(:disbursement, state, amount: incoming.amount_cents)
    disbursement.update_columns(transfer_type: "repayment")
    incoming.update_columns(linked_object_type: "Disbursement::Incoming", linked_object_id: disbursement.id)
    link_repayment(Repayment.new(disbursement:, amount_cents: incoming.amount_cents), repaid)
  end

  # Marks `repaying`, money in on the same ledger, as paying `repaid` back.
  # Each repays as much as the money it moved, so smaller money in repays part.
  def repay_by_marking(repaid, repaying:)
    link_repayment(Repayment.new(repaying_ledger_item: repaying, amount_cents: repaying.amount_cents), repaid)
  end

  private

  def link_repayment(repayment, repaid)
    repayment.repaid_ledger_item = repaid
    repayment.save!(validate: false)
    repayment
  end
end

RSpec.configure do |config|
  config.include RepaymentSupport
end
