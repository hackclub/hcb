# frozen_string_literal: true

class Authz::OrganizerPosition::Spending::Control::AllowancePolicy < Authz::ApplicationPolicy
  def create? = staff?(:write) || manager?

end
