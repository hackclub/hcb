# frozen_string_literal: true

class WebauthnCredentialPolicy < ApplicationPolicy
  def destroy? = staff?(:write) || (user.present? && record.user == user)

end
