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

end
