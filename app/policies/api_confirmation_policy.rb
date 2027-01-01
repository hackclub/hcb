# frozen_string_literal: true

class ApiConfirmationPolicy < ApplicationPolicy
  admin_resource :confirmations

  # The request holds whatever the app wants to send, bank details included.
  # The person has to see it all to approve it.
  sensitive :request, with: :show?
  public_field :summary, :status, :expires_at, :operation_id

  def show? = user.present? && record.user_id == user.id
  def approve? = show? && !impersonating?
  def deny? = approve?

  private

  def impersonating? = user_session.present? && user_session.impersonated?
  def token_organizations = []

end
