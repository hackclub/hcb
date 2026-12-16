# frozen_string_literal: true

module Authz
  class PaymentRecipientPolicy < ApplicationPolicy
    def show? = member?
    def destroy? = member?

  end
end
