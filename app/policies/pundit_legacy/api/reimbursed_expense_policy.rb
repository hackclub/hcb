# frozen_string_literal: true

class PunditLegacy::Api::ReimbursedExpensePolicy < ::Api::ApplicationPolicy
  def show?
    record.event.is_public?
  end

end
