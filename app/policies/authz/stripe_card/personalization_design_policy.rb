# frozen_string_literal: true

class Authz::StripeCard::PersonalizationDesignPolicy < Authz::ApplicationPolicy
  def show? = staff?(:read)
  def make_common? = staff?(:write)
  def make_unlisted? = staff?(:write)

end
