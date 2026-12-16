# frozen_string_literal: true

class Authz::MailboxAddressPolicy < Authz::ApplicationPolicy
  def create? = user.present?
  def show? = record.user == user
  def activate? = record.user == user

end
