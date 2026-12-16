# frozen_string_literal: true

class Authz::Donation::TierPolicy < Authz::ApplicationPolicy
  def can_update_event? = allowed_to?(:update?, record.event)
  alias_rule :set_index?, :new?, :create?, :edit?, :update?, :destroy?, to: :can_update_event?

end
