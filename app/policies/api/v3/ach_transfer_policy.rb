# frozen_string_literal: true

class Api::V3::AchTransferPolicy < ApplicationPolicy
  def show? = record.event.publicly_visible?

end
