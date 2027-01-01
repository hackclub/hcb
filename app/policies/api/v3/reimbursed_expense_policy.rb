# frozen_string_literal: true

class Api::V3::ReimbursedExpensePolicy < ApplicationPolicy
  def show? = record.event.publicly_visible?

end
