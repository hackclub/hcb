# frozen_string_literal: true

class PunditLegacy::PaypalTransferPolicy < ::ApplicationPolicy
  def approve?
    user&.admin?
  end

  def reject?
    user_who_can_transfer?
  end

  def mark_failed?
    user&.admin?
  end

  private

  def user_who_can_transfer?
    EventPolicy.new(user, record.event).create_transfer?
  end

end
