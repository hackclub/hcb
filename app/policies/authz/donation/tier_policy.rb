# frozen_string_literal: true

class Authz::Donation::TierPolicy < Authz::ApplicationPolicy
  # Without an org there are no managers to ask: staff only, as EventPolicy#update? answers.
  def can_update_event? = record.event ? allowed_to?(:update?, record.event) : staff?(:write)
  alias_rule :set_index?, :new?, :create?, :edit?, :update?, :destroy?, to: :can_update_event?

end
