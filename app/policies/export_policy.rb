# frozen_string_literal: true

class ExportPolicy < ApplicationPolicy
  admin_resource :exports

  public_field :status, :api_type, :format, :event_id, :parameters, :file, :created_at, :completed_at, :failed_at

  # Only the person who asked for it. It was made with what they could see then,
  # so a token limited to other organizations can't have it.
  def show? = user.present? && record.requested_by_id == user.id && record.api_authorization_id.present?
  def create? = show?

  relation_scope do |relation|
    next relation.none if user.nil?

    own = relation.where(requested_by: user).where.not(api_authorization_id: nil)
    next own unless api&.organization_limited?

    own.where(event_id: nil).or(own.where(event_id: api.allowed_event_ids.to_a))
  end

  private

  def token_organizations = [record.try(:event)].compact

end
