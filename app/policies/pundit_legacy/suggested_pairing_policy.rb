# frozen_string_literal: true

class PunditLegacy::SuggestedPairingPolicy < ::ApplicationPolicy
  def ignore?
    record.receipt.user == user && record.receipt.receiptable.nil?
  end

  def accept?
    record.receipt.user == user && record.receipt.receiptable.nil?
  end

end
