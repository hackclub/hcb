# frozen_string_literal: true

class Authz::Api::HcbCodePolicy < Authz::ApplicationPolicy
  def show? = record.events.any?(&:is_public?)

end
