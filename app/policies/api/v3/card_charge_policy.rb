# frozen_string_literal: true

class Api::V3::CardChargePolicy < ApplicationPolicy
  def show? = record.event.is_public?

end
