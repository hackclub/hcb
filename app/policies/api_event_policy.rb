# frozen_string_literal: true

class ApiEventPolicy < ApplicationPolicy
  admin_resource :events

  public_field :event_type, :resource_type, :resource_public_id, :event_id, :created_at

  # Rows the caller could be allowed to see: their organizations', and their own.
  # Whether they may see the record itself is asked about each one (see
  # Api::V5::EventsController).
  relation_scope do |relation|
    next relation.none if user.nil?

    event_ids = Authz::Membership.event_ids_with_role(user, :reader, within: api&.allowed_event_ids)
    own = relation.where(user_id: user.id)
    own = own.where(event_id: nil).or(own.where(event_id: api.allowed_event_ids.to_a)) if api&.organization_limited?
    relation.where(event_id: event_ids).or(own)
  end

  # Once a record is gone, nobody can be asked about it. Its audience says who
  # could have seen it.
  def show_deleted?
    return true if user && record.user_id == user.id
    return reader?(record.event) if record.audiences.include?("readers")

    record.audiences.include?("managers") && manager?(record.event)
  end

end
