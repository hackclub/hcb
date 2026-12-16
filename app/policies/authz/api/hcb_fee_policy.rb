# frozen_string_literal: true

class Authz::Api::HcbFeePolicy < Authz::ApplicationPolicy
  def show? = record.event.is_public?

end
