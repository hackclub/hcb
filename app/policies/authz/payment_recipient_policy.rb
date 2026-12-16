# frozen_string_literal: true

class Authz::PaymentRecipientPolicy < Authz::ApplicationPolicy
  def show? = member?
  def destroy? = member?

end
