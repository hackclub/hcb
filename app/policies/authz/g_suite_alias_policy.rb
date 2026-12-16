# frozen_string_literal: true

class Authz::GSuiteAliasPolicy < Authz::ApplicationPolicy
  def create? = staff?(:write) || manager?
  def destroy? = staff?(:write) || manager?

  private

  def membership_event = record.g_suite.event

end
