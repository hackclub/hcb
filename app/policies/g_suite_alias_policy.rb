# frozen_string_literal: true

class GSuiteAliasPolicy < ApplicationPolicy
  # The record is a GSuiteAccount where views ask about adding an alias to it.
  def create? = admin_or_unrevoked_manager?
  def destroy? = admin_or_unrevoked_manager?

  private

  def admin_or_unrevoked_manager?
    staff?(:write) || (manager? && !record.g_suite.revocation&.revoked?)
  end

  def membership_event = record.g_suite.event

end
