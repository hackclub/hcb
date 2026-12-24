# frozen_string_literal: true

class TransactionPolicy < ApplicationPolicy
  def index? = staff?(:read)

  # removing is_public check due to https://github.com/hackclub/hcb/issues/675
  def show? = staff?(:read) || reader?
  # The rename button is enabled for the team; renaming needs update?.
  alias_rule :use_rename_button?, to: :auditor_or_reader?
  def edit? = member?
  def update? = member?

  private

  def membership_event = record&.event

end
