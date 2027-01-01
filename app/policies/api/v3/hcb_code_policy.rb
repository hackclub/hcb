# frozen_string_literal: true

class Api::V3::HcbCodePolicy < ApplicationPolicy
  def show? = record.events.any?(&:publicly_visible?)

end
