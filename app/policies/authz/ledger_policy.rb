# frozen_string_literal: true

module Authz
  class LedgerPolicy < ApplicationPolicy
    def show? = staff?(:read) || reader?

    private

    def membership_event = record.event || record.card_grant&.event

  end
end
