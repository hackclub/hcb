# frozen_string_literal: true

class Authz::PaypalTransferPolicy < Authz::ApplicationPolicy
  def approve? = staff?(:write)
  def reject? = allowed_to?(:create_transfer?, record.event)
  def mark_failed? = staff?(:write)

end
