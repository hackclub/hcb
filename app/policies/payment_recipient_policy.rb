# frozen_string_literal: true

class PaymentRecipientPolicy < ApplicationPolicy
  def show? = member?
  def destroy? = member?

end
