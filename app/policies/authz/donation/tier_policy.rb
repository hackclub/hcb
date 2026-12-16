# frozen_string_literal: true

class Authz::Donation::TierPolicy < Authz::ApplicationPolicy
  # Pundit's EventPolicy let admins update a nil org; Action Policy can't look one up.
  def can_update_event? = record.event ? allowed_to?(:update?, record.event) : staff?(:write)
  alias_rule :set_index?, :new?, :create?, :edit?, :update?, :destroy?, to: :can_update_event?

end
