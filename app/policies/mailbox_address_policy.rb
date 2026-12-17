# frozen_string_literal: true

class MailboxAddressPolicy < ApplicationPolicy
  def create? = user.present?
  def show? = record.user == user
  def activate? = record.user == user

end
