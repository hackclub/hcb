# frozen_string_literal: true

class ApiAuthorizationPolicy < ApplicationPolicy
  admin_resource :authorized_applications

  # The last characters help a person tell their tokens apart. The token itself
  # is never stored here.
  public_field :name, :token_last_four, :kind, :application_id, :scopes, :all_organizations, :organizations,
               :payment_limit_cents, :expires_at, :revoked_at, :last_used_at, :created_at, :user_id

  def show? = user.present? && record.user_id == user.id
  def create? = show? && !impersonating?
  def revoke? = show? && !impersonating?

  private

  def impersonating? = user_session.present? && user_session.impersonated?
  def token_organizations = []

end
