# frozen_string_literal: true

class Api::V3::CheckDepositPolicy < ApplicationPolicy
  def show? = record.event.publicly_visible?

end
