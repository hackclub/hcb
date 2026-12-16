# frozen_string_literal: true

class Authz::Api::DonationPolicy < Authz::ApplicationPolicy
  def show? = !record.pending? && record.event.is_public?

end
