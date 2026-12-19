# frozen_string_literal: true

class TagPolicy < ApplicationPolicy
  # create? is asked about the org; the rest about a tag or a transaction.
  def show? = reader? || staff?(:read)
  def create? = member?(record)
  def update? = member?
  def destroy? = member?
  def toggle_tag? = member?

end
