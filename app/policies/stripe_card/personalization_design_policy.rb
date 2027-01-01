# frozen_string_literal: true

class StripeCard::PersonalizationDesignPolicy < ApplicationPolicy
  def show? = staff?(:read)
  # The design's page.
  def view_design_page? = staff?(:read)
  def make_common? = staff?(:write)
  def make_unlisted? = staff?(:write)

  # Unlisted designs among the choices when ordering a card.
  alias_rule :choose_unlisted_designs?, to: :auditor?

end
