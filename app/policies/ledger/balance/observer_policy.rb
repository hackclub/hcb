# frozen_string_literal: true

class Ledger::Balance::ObserverPolicy < ApplicationPolicy
  def create? = user == record.user && record.ledger.primary? && allowed_to?(:show?, record.ledger)
  def destroy? = user.present? && user == record.user

end
