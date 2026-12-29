# frozen_string_literal: true

class User::ReceiptEmailPolicy < ApplicationPolicy
  sensitive :email, with: :read?
  secret :verification_token

  def read? = user.present? && record.user == user
  alias_rule :create?, :verify?, :resend?, :destroy?, to: :read?

end
