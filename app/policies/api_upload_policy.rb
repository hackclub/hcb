# frozen_string_literal: true

class ApiUploadPolicy < ApplicationPolicy
  admin_resource :uploads

  public_field :status, :filename, :content_type, :byte_size, :expires_at, :created_at, :upload_url, :upload_headers

  # Only the authorization that made it, not even the same person's others.
  def show? = api.present? && record.api_authorization_id == api.authorization&.id
  def create? = show?

  private

  def token_organizations = []

end
