# frozen_string_literal: true

class TagPolicy < ApplicationPolicy
  admin_resource :tags

  public_field :event_id, :label, :color, :emoji, :sort_index, :created_at

  # create? is asked about the org; the rest about a tag or a transaction.
  def show? = reader? || staff?(:read)
  # A public organization's transactions show their tags
  def api_show? = show? || record.event.publicly_visible?
  def create? = member?(record)
  def update? = member?
  def destroy? = member?
  def toggle_tag? = member?

  relation_scope do |relation|
    relation.where(event_id: Authz::Membership.event_ids_with_role(user, :reader, within: api&.allowed_event_ids))
  end

  relation_scope(:public) do |relation, organization:|
    organization.publicly_visible? ? relation.where(event_id: organization.id) : relation.none
  end

end
