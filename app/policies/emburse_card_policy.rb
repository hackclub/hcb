# frozen_string_literal: true

class EmburseCardPolicy < ApplicationPolicy
  def index? = staff?(:read)
  # The card's last four digits, and links to its page.
  alias_rule :view_card_number?, :open_card_page?, to: :auditor_or_reader?
  def show? = reader? || staff?(:read)

  # The link to the card on Emburse.
  def view_on_emburse? = staff?(:read) || record.user == user

end
