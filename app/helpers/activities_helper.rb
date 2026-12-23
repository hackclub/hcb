# frozen_string_literal: true

module ActivitiesHelper
  # The activities a feed can render: drops those whose record is gone, unless
  # it's a kind of record whose activity still renders after deletion.
  #
  # @param activities [Enumerable<PublicActivity::Activity>]
  # @return [Array<PublicActivity::Activity>]
  def renderable_activities(activities)
    activities.reject { |activity| activity.trackable.nil? && !activity.trackable_is_deletable? }
  end

  # An organization's name, linked if the viewer can open the organization. A
  # transfer's activity shows in both organizations' feeds, and the link would
  # tell one the other's slug.
  #
  # @param viewer [User, nil] who the activity is rendered for. Outside a request
  #   (Turbo broadcasts, Discord) that isn't the controller's current user.
  def activity_organization_link(activity, organization, viewer:)
    linked = if viewer&.id == User::SYSTEM_USER_ID
               # Discord::ProcessNotificationJob renders as the system user, who is an
               # admin, but posts to the channel of the activity's organization.
               organization.is_public? || organization.id == activity.serialized_event_id
             else
               Authz.for(viewer).allowed_to?(:show?, organization, with: EventPolicy)
             end

    link_to_if linked, organization.name, organization
  end

end
