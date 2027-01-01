# frozen_string_literal: true

class Api::V3::DonationPolicy < ApplicationPolicy
  def show? = !record.pending? && record.event.publicly_visible?

end
