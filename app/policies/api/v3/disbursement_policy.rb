# frozen_string_literal: true

class Api::V3::DisbursementPolicy < ApplicationPolicy
  def show? = record.event.publicly_visible?

end
