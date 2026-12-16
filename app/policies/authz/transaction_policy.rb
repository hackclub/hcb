# frozen_string_literal: true

class Authz::TransactionPolicy < Authz::ApplicationPolicy
  def index? = staff?(:read)

  # removing is_public check due to https://github.com/hackclub/hcb/issues/675
  def show? = staff?(:read) || reader?
  def edit? = member?
  def update? = member?

  private

  def membership_event = record&.event

end
