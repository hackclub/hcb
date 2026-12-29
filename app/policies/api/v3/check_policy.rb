# frozen_string_literal: true

class Api::V3::CheckPolicy < ApplicationPolicy
  def show? = record.event.is_public?

end
