# frozen_string_literal: true

class EmburseCardPolicy < ApplicationPolicy
  def index? = staff?(:read)
  def show? = reader? || staff?(:read)

  # The link to the card on Emburse.
  def view_on_emburse? = staff?(:read) || record.user == user

end
