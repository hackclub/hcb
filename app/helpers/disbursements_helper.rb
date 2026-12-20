# frozen_string_literal: true

module DisbursementsHelper
  # An expense picked for a repayment, as the repayment picker hands it to the
  # transfer form. The icon and status come rendered, so the form can list the
  # picks like ledger rows. `amount` is what's being repaid on it (everything
  # left, unless less was chosen), `max` is everything left, and `total` is the
  # whole expense, which is more than `max` once some of it has been repaid.
  def repaid_transaction_data(item, unrepaid_cents, repaid_cents: unrepaid_cents)
    {
      id: item.hashid,
      memo: item.memo,
      date: item.datetime.strftime("%b %e, %Y"),
      amount: format("%.2f", repaid_cents / 100.0),
      max: format("%.2f", unrepaid_cents / 100.0),
      total: format("%.2f", item.amount_cents.abs / 100.0),
      type: item.humanized_type,
      pending: item.pending?,
      icon: render("ledger/items/icon", ledger_item: item).strip,
      status: render("ledger/items/status", ledger_item: item).strip,
    }
  end


end
