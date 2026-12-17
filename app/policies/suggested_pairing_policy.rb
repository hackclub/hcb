# frozen_string_literal: true

class SuggestedPairingPolicy < ApplicationPolicy
  def ignore? = own_unpaired_receipt?
  def accept? = own_unpaired_receipt?

  private

  def own_unpaired_receipt? = record.receipt.user == user && record.receipt.receiptable.nil?

end
