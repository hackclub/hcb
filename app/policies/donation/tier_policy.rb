# frozen_string_literal: true

class Donation::TierPolicy < ApplicationPolicy
  # A tier with no org has no EventPolicy to ask, so only admins can.
  def can_update_event? = record.event ? allowed_to?(:update?, record.event) : staff?(:write)
  alias_rule :set_index?, :new?, :create?, :edit?, :update?, :destroy?, to: :can_update_event?

end
