# frozen_string_literal: true

class Authz::Api::ReimbursedExpensePolicy < Authz::ApplicationPolicy
  def show? = record.event.is_public?

end
