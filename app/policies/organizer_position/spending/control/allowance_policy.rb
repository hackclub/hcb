# frozen_string_literal: true

class OrganizerPosition::Spending::Control::AllowancePolicy < ApplicationPolicy
  def create? = staff?(:write) || manager?

end
